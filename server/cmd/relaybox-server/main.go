package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"syscall"
	"time"

	"github.com/relaybox/server/internal/api"
	"github.com/relaybox/server/internal/config"
	"github.com/relaybox/server/internal/hub"
	"github.com/relaybox/server/internal/mdns"
	"github.com/relaybox/server/internal/media"
	"github.com/relaybox/server/internal/store"
)

func main() {
	defaultDataDir := "./data"
	if home, err := os.UserHomeDir(); err == nil {
		defaultDataDir = filepath.Join(home, ".relaybox")
	}

	dataDir := flag.String("data", defaultDataDir, "directory for database, config, and uploaded files")
	name := flag.String("name", "", "server display name (e.g. Office or Home)")
	port := flag.Int("port", 0, "TCP port to listen on (default 8765)")
	maxIOMbps := flag.Int("max-io-mbps", -1, "max disk I/O speed in MB/s (default 100, 0 = unlimited)")
	noMDNS := flag.Bool("no-mdns", false, "disable mDNS service advertisement")
	flag.Parse()

	cfg, err := config.LoadOrInit(*dataDir, *name, *port, *maxIOMbps)
	if err != nil {
		log.Fatalf("load config: %v", err)
	}
	snap := cfg.Snapshot()

	st, err := store.Open(*dataDir)
	if err != nil {
		log.Fatalf("open store: %v", err)
	}
	defer st.Close()

	mm, err := media.NewManager(*dataDir)
	if err != nil {
		log.Fatalf("init media manager: %v", err)
	}

	wsHub := hub.New()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	go mm.StartCleaner(ctx, st, cfg, func(deletedID int64) {
		wsHub.Broadcast("message.deleted", map[string]int64{"id": deletedID})
	})

	var adv *mdns.Advertiser
	if !*noMDNS {
		adv, err = mdns.Start(snap.ServerID, snap.Name, snap.Port)
		if err != nil {
			log.Printf("warning: mDNS advertise failed: %v", err)
		} else {
			defer adv.Close()
		}
	}

	apiSrv := api.NewServer(cfg, st, mm, wsHub)
	httpSrv := &http.Server{
		Addr:              fmt.Sprintf(":%d", snap.Port),
		Handler:           apiSrv.Handler(),
		ReadHeaderTimeout: 15 * time.Second,
	}

	ln, err := net.Listen("tcp4", fmt.Sprintf("0.0.0.0:%d", snap.Port))
	if err != nil {
		log.Fatalf("listen tcp4 :%d failed (port may be in use): %v", snap.Port, err)
	}

	printBanner(snap, *dataDir)

	errCh := make(chan error, 1)
	go func() {
		if err := httpSrv.Serve(ln); err != nil && err != http.ErrServerClosed {
			errCh <- err
		}
	}()

	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)

	select {
	case err := <-errCh:
		log.Fatalf("server error: %v", err)
	case sig := <-sigCh:
		log.Printf("received %s, shutting down...", sig)
		cancel()
		shutCtx, shutCancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer shutCancel()
		_ = httpSrv.Shutdown(shutCtx)
	}
}

func printBanner(snap config.Config, dataDir string) {
	ips := mdns.LocalIPv4s()
	fmt.Println("==========================================")
	fmt.Printf(" RelayBox Server v%s\n", config.Version)
	fmt.Printf(" Name:      %s\n", snap.Name)
	fmt.Printf(" Server ID: %s\n", snap.ServerID)
	fmt.Printf(" Data Dir:  %s\n", dataDir)
	if snap.MaxIOMbps > 0 {
		fmt.Printf(" I/O Limit: %d MB/s\n", snap.MaxIOMbps)
	} else {
		fmt.Printf(" I/O Limit: unlimited\n")
	}
	fmt.Printf(" Token:     %s\n", snap.Token)
	fmt.Printf(" Local UI:  http://localhost:%d\n", snap.Port)
	for _, ip := range ips {
		fmt.Printf(" LAN URL:   http://%s:%d/?token=%s\n", ip, snap.Port, snap.Token)
	}
	fmt.Println("==========================================")
}
