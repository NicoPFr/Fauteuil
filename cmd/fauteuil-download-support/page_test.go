package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestWritePageSelectsFirstCoverAndKeepsLocalLinks(t *testing.T) {
	dir := t.TempDir()
	title := `Film: L'été & "nuit" #1`
	video := filepath.Join(dir, title+".mp4")
	for _, filename := range []string{video, filepath.Join(dir, title+".png"), filepath.Join(dir, title+".jpg")} {
		if err := os.WriteFile(filename, nil, 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err := writePage(video); err != nil {
		t.Fatal(err)
	}
	content, err := os.ReadFile(filepath.Join(dir, "Accueil cinéma.html"))
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{
		`<title>Film: L&#39;été &amp; &#34;nuit&#34; #1</title>`,
		`url("Film%3A%20L%27%C3%A9t%C3%A9%20&%20%22nuit%22%20%231.jpg")`,
		`href="Film%3A%20L%27%C3%A9t%C3%A9%20&amp;%20%22nuit%22%20%231.mp4"`,
	} {
		if !strings.Contains(string(content), want) {
			t.Errorf("generated page does not contain %q", want)
		}
	}
}

func TestWritePageWithoutCoverDoesNotCreateFile(t *testing.T) {
	dir := t.TempDir()
	if err := writePage(filepath.Join(dir, "Film.mp4")); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(dir, "Accueil cinéma.html")); !os.IsNotExist(err) {
		t.Fatalf("a movie without a cover unexpectedly has an index page: %v", err)
	}
}
