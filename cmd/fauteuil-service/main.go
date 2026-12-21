// Command fauteuil-service runs the compiled native application's loopback API.
package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/NicoPFr/Fauteuil/internal/gateway"
)

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	if os.Getenv("FAUTEUIL_LIFETIME_STDIN") == "1" {
		// The macOS launcher owns the other end. EOF closes an orphaned service.
		go func() {
			_, _ = io.Copy(io.Discard, os.Stdin)
			stop()
		}()
	}
	if err := run(ctx); err != nil {
		slog.Error("Fauteuil", "error", err)
		os.Exit(1)
	}
}

func run(ctx context.Context) error {
	config, err := gateway.ConfigFromEnvironment()
	if err != nil {
		return err
	}
	listener, err := net.Listen("tcp4", config.Address())
	if err != nil {
		return err
	}
	defer func() { _ = listener.Close() }()

	service, err := gateway.Open(ctx, config)
	if err != nil {
		return err
	}
	defer func() { _ = service.Close() }()

	bound, ok := listener.Addr().(*net.TCPAddr)
	if !ok || bound.Port < 1 || bound.Port > 65535 {
		return errors.New("adresse locale invalide")
	}
	server := http.Server{
		Handler:           service.Handler(uint16(bound.Port)),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       30 * time.Second,
		IdleTimeout:       45 * time.Second,
		MaxHeaderBytes:    64 << 10,
		BaseContext:       func(net.Listener) context.Context { return ctx },
	}
	results := make(chan error, 1)
	go func() { results <- server.Serve(listener) }()
	fmt.Printf("ready %s\n", bound.String())
	select {
	case <-ctx.Done():
		shutdown, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if err := server.Shutdown(shutdown); err != nil {
			return errors.Join(err, server.Close())
		}
		if err := <-results; !errors.Is(err, http.ErrServerClosed) {
			return err
		}
		return nil
	case err := <-results:
		if errors.Is(err, http.ErrServerClosed) {
			return nil
		}
		return err
	}
}
