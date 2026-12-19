// Package gateway implements Fauteuil's authenticated native loopback API.
package gateway

import (
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
)

// Config preserves the locations and session token supplied by the macOS window.
type Config struct {
	DataDir   string
	MoviesDir string
	Runtime   string
	Token     string
	Port      uint16
}

// ConfigFromEnvironment loads the native launch contract.
func ConfigFromEnvironment() (Config, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return Config{}, err
	}
	config := Config{
		DataDir:   envDefault("CINEMA_DATA_DIR", filepath.Join(home, "Movies", "Youtube", "Cinema")),
		MoviesDir: envDefault("CINEMA_MOVIES_DIR", filepath.Join(home, "Movies", "Youtube", "Movies")),
		Runtime:   os.Getenv("FAUTEUIL_RUNTIME"),
		Token:     os.Getenv("CINEMA_IMPORT_TOKEN"),
		Port:      8765,
	}
	if value, hasPort := os.LookupEnv("CINEMA_PORT"); hasPort {
		port, err := strconv.ParseUint(value, 10, 16)
		if err != nil {
			return Config{}, errors.New("CINEMA_PORT est invalide")
		}
		config.Port = uint16(port)
	}
	return config, config.validate()
}

func envDefault(name, fallback string) string {
	if value := os.Getenv(name); value != "" {
		return value
	}
	return fallback
}

// Address only allows a listener on the local IPv4 loopback interface.
func (c Config) Address() string {
	return net.JoinHostPort("127.0.0.1", strconv.Itoa(int(c.Port)))
}

func (c Config) validate() error {
	if c.Token == "" {
		return errors.New("le jeton de session CINEMA_IMPORT_TOKEN est obligatoire")
	}
	if !filepath.IsAbs(c.DataDir) || !filepath.IsAbs(c.MoviesDir) {
		return errors.New("les dossiers de Fauteuil doivent être absolus")
	}
	if c.Runtime != "" && !filepath.IsAbs(c.Runtime) {
		return errors.New("FAUTEUIL_RUNTIME doit être un dossier absolu")
	}
	return nil
}

func establishedPath(path string) (string, error) {
	resolved, err := filepath.EvalSymlinks(path)
	if errors.Is(err, os.ErrNotExist) {
		// The user may open Fauteuil before creating their Movies folder.
		return filepath.Clean(path), nil
	}
	if err != nil {
		return "", fmt.Errorf("résoudre le dossier %s: %w", filepath.Base(path), err)
	}
	return resolved, nil
}
