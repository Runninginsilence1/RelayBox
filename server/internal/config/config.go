package config

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"

	"github.com/google/uuid"
)

const Version = "1.0.0"

type Config struct {
	mu            sync.RWMutex `json:"-"`
	path          string       `json:"-"`
	ServerID      string       `json:"server_id"`
	Name          string       `json:"name"`
	Token         string       `json:"token"`
	Port          int          `json:"port"`
	RetentionDays int          `json:"retention_days"`
	MaxStorageMB  int64        `json:"max_storage_mb"`
	MaxIOMbps     int          `json:"max_io_mbps"`
}

func LoadOrInit(dataDir, nameOverride string, portOverride int, maxIOMbpsOverride int) (*Config, error) {
	if err := os.MkdirAll(dataDir, 0o755); err != nil {
		return nil, err
	}
	cfgPath := filepath.Join(dataDir, "config.json")

	cfg := &Config{
		path:          cfgPath,
		Port:          8765,
		RetentionDays: 7,
		MaxStorageMB:  10240, // 10 GB default
		MaxIOMbps:     100,   // 100 MB/s default to protect external drives
	}

	raw, err := os.ReadFile(cfgPath)
	if err != nil {
		if !errors.Is(err, os.ErrNotExist) {
			return nil, err
		}
		hostname, _ := os.Hostname()
		if hostname == "" {
			hostname = "RelayBox"
		}
		cfg.ServerID = uuid.NewString()
		cfg.Name = hostname
		cfg.Token = generateToken(24)
		if nameOverride != "" {
			cfg.Name = nameOverride
		}
		if portOverride > 0 {
			cfg.Port = portOverride
		}
		if maxIOMbpsOverride >= 0 {
			cfg.MaxIOMbps = maxIOMbpsOverride
		}
		if err := cfg.Save(); err != nil {
			return nil, err
		}
		return cfg, nil
	}

	if err := json.Unmarshal(raw, cfg); err != nil {
		return nil, err
	}
	changed := false
	if cfg.ServerID == "" {
		cfg.ServerID = uuid.NewString()
		changed = true
	}
	if cfg.Token == "" {
		cfg.Token = generateToken(24)
		changed = true
	}
	if cfg.Port <= 0 {
		cfg.Port = 8765
		changed = true
	}
	if nameOverride != "" && nameOverride != cfg.Name {
		cfg.Name = nameOverride
		changed = true
	}
	if portOverride > 0 && portOverride != cfg.Port {
		cfg.Port = portOverride
		changed = true
	}
	if maxIOMbpsOverride >= 0 && maxIOMbpsOverride != cfg.MaxIOMbps {
		cfg.MaxIOMbps = maxIOMbpsOverride
		changed = true
	}
	if changed {
		if err := cfg.Save(); err != nil {
			return nil, err
		}
	}
	return cfg, nil
}

func (c *Config) Save() error {
	c.mu.RLock()
	data, err := json.MarshalIndent(c, "", "  ")
	path := c.path
	c.mu.RUnlock()
	if err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func (c *Config) Snapshot() Config {
	c.mu.RLock()
	defer c.mu.RUnlock()
	return Config{
		ServerID:      c.ServerID,
		Name:          c.Name,
		Token:         c.Token,
		Port:          c.Port,
		RetentionDays: c.RetentionDays,
		MaxStorageMB:  c.MaxStorageMB,
		MaxIOMbps:     c.MaxIOMbps,
	}
}

func (c *Config) UpdateSettings(name *string, retentionDays *int, maxStorageMB *int64, maxIOMbps *int) error {
	c.mu.Lock()
	if name != nil && *name != "" {
		c.Name = *name
	}
	if retentionDays != nil && *retentionDays >= 0 {
		c.RetentionDays = *retentionDays
	}
	if maxStorageMB != nil && *maxStorageMB >= 0 {
		c.MaxStorageMB = *maxStorageMB
	}
	if maxIOMbps != nil && *maxIOMbps >= 0 {
		c.MaxIOMbps = *maxIOMbps
	}
	c.mu.Unlock()
	return c.Save()
}

func generateToken(numBytes int) string {
	b := make([]byte, numBytes)
	if _, err := rand.Read(b); err != nil {
		return uuid.NewString()
	}
	return hex.EncodeToString(b)
}
