package mdns

import (
	"fmt"
	"net"
	"sort"
	"strings"

	"github.com/grandcat/zeroconf"
)

const ServiceType = "_relaybox._tcp"

type Advertiser struct {
	server *zeroconf.Server
}

func Start(serverID, name string, port int) (*Advertiser, error) {
	instanceName := fmt.Sprintf("RelayBox-%s", shortID(serverID))
	txt := []string{
		"id=" + serverID,
		"name=" + name,
		"ver=1",
	}
	srv, err := zeroconf.Register(instanceName, ServiceType, "local.", port, txt, nil)
	if err != nil {
		return nil, err
	}
	return &Advertiser{server: srv}, nil
}

func (a *Advertiser) Close() {
	if a != nil && a.server != nil {
		a.server.Shutdown()
	}
}

func shortID(id string) string {
	if len(id) >= 8 {
		return id[:8]
	}
	return id
}

// LocalIPv4s returns active non-loopback LAN IPv4 addresses sorted with private LANs first.
func LocalIPv4s() []string {
	ifaces, err := net.Interfaces()
	if err != nil {
		return nil
	}
	type candidate struct {
		ip       string
		priority int
	}
	var cands []candidate

	for _, iface := range ifaces {
		if iface.Flags&net.FlagUp == 0 || iface.Flags&net.FlagLoopback != 0 {
			continue
		}
		lowerName := strings.ToLower(iface.Name)
		// Deprioritize virtual/tunnel interfaces.
		isVirtual := strings.HasPrefix(lowerName, "utun") ||
			strings.HasPrefix(lowerName, "tun") ||
			strings.HasPrefix(lowerName, "tap") ||
			strings.HasPrefix(lowerName, "docker") ||
			strings.HasPrefix(lowerName, "veth") ||
			strings.HasPrefix(lowerName, "bridge") ||
			strings.HasPrefix(lowerName, "lo") ||
			strings.Contains(lowerName, "vmware") ||
			strings.Contains(lowerName, "virtual")

		addrs, err := iface.Addrs()
		if err != nil {
			continue
		}
		for _, addr := range addrs {
			ipNet, ok := addr.(*net.IPNet)
			if !ok {
				continue
			}
			ip4 := ipNet.IP.To4()
			if ip4 == nil || ip4.IsLoopback() || ip4.IsLinkLocalUnicast() {
				continue
			}
			prio := 10
			if isVirtual {
				prio = 100
			} else if ip4[0] == 192 && ip4[1] == 168 {
				prio = 1
			} else if ip4[0] == 10 {
				prio = 2
			} else if ip4[0] == 172 && ip4[1] >= 16 && ip4[1] <= 31 {
				prio = 3
			}
			cands = append(cands, candidate{ip: ip4.String(), priority: prio})
		}
	}

	sort.Slice(cands, func(i, j int) bool {
		if cands[i].priority != cands[j].priority {
			return cands[i].priority < cands[j].priority
		}
		return cands[i].ip < cands[j].ip
	})

	seen := make(map[string]struct{}, len(cands))
	out := make([]string, 0, len(cands))
	for _, c := range cands {
		if _, ok := seen[c.ip]; ok {
			continue
		}
		seen[c.ip] = struct{}{}
		out = append(out, c.ip)
	}
	return out
}
