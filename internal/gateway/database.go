package gateway

import (
	"context"
	"database/sql"
	_ "embed"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"

	_ "github.com/mattn/go-sqlite3"
)

//go:embed schema.sql
var catalogueSchema string

func openDatabase(ctx context.Context, dataDir string) (*sql.DB, error) {
	path := filepath.Join(dataDir, "catalogue.sqlite3")
	if info, err := os.Lstat(path); err == nil && !info.Mode().IsRegular() {
		return nil, errors.New("le catalogue SQLite doit être un fichier normal")
	} else if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}

	location := url.URL{Scheme: "file", Path: path, RawQuery: "_busy_timeout=5000&_txlock=immediate"}
	db, err := sql.Open("sqlite3", location.String())
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(4)
	if err := initializeDatabase(ctx, db); err != nil {
		return nil, errors.Join(err, db.Close())
	}
	return db, nil
}

func withWrite(ctx context.Context, db *sql.DB, fn func(*sql.Tx) error) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback() }()
	if err := fn(tx); err != nil {
		return err
	}
	return tx.Commit()
}

func initializeDatabase(ctx context.Context, db *sql.DB) error {
	return withWrite(ctx, db, func(tx *sql.Tx) error {
		if _, err := tx.ExecContext(ctx, catalogueSchema); err != nil {
			return fmt.Errorf("initialiser le catalogue SQLite: %w", err)
		}
		if err := addMissingColumns(ctx, tx); err != nil {
			return err
		}
		// The guard matches the migrations performed by released versions.
		_, err := tx.ExecContext(ctx, `
			insert or ignore into profiles values('default','Principal','🍿');
			insert or ignore into watchlist_profile
				select 'default',id,title,thumb,duration,channel,added from watchlist
				where not exists (select 1 from settings where key='profile_migration_done');
			insert or ignore into playback_profile
				select 'default',id,path,current,duration,updated from playback
				where not exists (select 1 from settings where key='profile_migration_done');
			insert or ignore into settings values('profile_migration_done','1');`)
		return err
	})
}

func addMissingColumns(ctx context.Context, tx *sql.Tx) error {
	tables := []struct {
		name    string
		columns []struct{ name, definition string }
	}{
		{"videos", []struct{ name, definition string }{
			{"genre", "text not null default ''"},
			{"tags", "text not null default '[]'"},
			{"channel_id", "text not null default ''"},
			{"published_at", "text not null default ''"},
		}},
		{"video_synopses", []struct{ name, definition string }{{"youtube_state", "text not null default ''"}}},
		{"temporary_downloads", []struct{ name, definition string }{{"kept", "integer not null default 0"}}},
		{"local_metadata", []struct{ name, definition string }{{"tags", "text"}}},
	}
	for _, table := range tables {
		// Table and column names are static above, never taken from the database.
		rows, err := tx.QueryContext(ctx, "select name from pragma_table_info(?)", table.name)
		if err != nil {
			return err
		}
		columns := make(map[string]bool)
		for rows.Next() {
			var name string
			if err := rows.Scan(&name); err != nil {
				return errors.Join(err, rows.Close())
			}
			columns[name] = true
		}
		if err := errors.Join(rows.Err(), rows.Close()); err != nil {
			return err
		}
		for _, column := range table.columns {
			if !columns[column.name] {
				if _, err := tx.ExecContext(ctx, "alter table "+table.name+" add column "+column.name+" "+column.definition); err != nil {
					return err
				}
			}
		}
	}
	return nil
}

type rowQuery interface {
	QueryRowContext(context.Context, string, ...any) *sql.Row
}

func activeProfile(ctx context.Context, store rowQuery) (string, error) {
	var profile string
	err := store.QueryRowContext(ctx, "select coalesce((select value from settings where key='active_profile'),'default')").Scan(&profile)
	return profile, err
}
