package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestDownloadBudget(t *testing.T) {
	tests := []struct {
		name        string
		args        []string
		reserve     string
		twitch      bool
		plan        string
		requirement string
	}{
		{
			name:        "separate tracks and alternate audio",
			args:        []string{"Movies", "400.9", "600.4", "155.8", "137+140", "137", "140", "0", "0", "141", "10.8", "-", "500"},
			plan:        `{"combined":"137+140","formats":[["137",600],["140",155],["141",10]]}`,
			requirement: "536872442",
		},
		{
			name:        "combined fallback with invalid estimates",
			args:        []string{"Movies", "2e2", "999", "999", "18", "137", "-", "0", "0", "140", "nan", "dangling"},
			reserve:     "-10",
			plan:        `{"combined":"18","formats":[["18",200],["140",0]]}`,
			requirement: "536871312",
		},
		{
			name:        "Twitch bitrate estimate and custom reserve",
			args:        []string{"Movies", "1", "70", "30", "720p", "-", "-", "15.9", "500.9"},
			reserve:     "800000000.7",
			twitch:      true,
			plan:        `{"combined":"720p","formats":[["720p",1]]}`,
			requirement: "801875000",
		},
		{
			name:        "estimate keeps decimal number beyond 64 bits",
			args:        []string{"Movies", "18446744073709551616", "0", "0", "18", "-", "-", "0", "0"},
			plan:        `{"combined":"18","formats":[["18",18446744073709551616]]}`,
			requirement: "36893488147955974144",
		},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			plan, required := downloadBudget(test.args, test.reserve, test.twitch)
			content, err := json.Marshal(plan)
			if err != nil {
				t.Fatal(err)
			}
			if got := string(content); got != test.plan {
				t.Errorf("plan = %s, want %s", got, test.plan)
			}
			if got := required.String(); got != test.requirement {
				t.Errorf("required space = %s, want %s", got, test.requirement)
			}
		})
	}
}

func TestCheckSpacePublishesPlanOnlyOnSuccess(t *testing.T) {
	stage := t.TempDir()
	movies := filepath.Join(stage, "Movies")
	if err := os.Mkdir(movies, 0o700); err != nil {
		t.Fatal(err)
	}
	args := []string{movies, "10.5", "0", "0", "18", "-", "-", "0", "0"}
	plan := filepath.Join(stage, ".cinema-formats.json")
	if err := checkSpace(args, "18446744073709551616", false); err == nil ||
		!strings.HasPrefix(err.Error(), "CINEMA_DISK_REQUIRED 18446744073709551636 ") {
		t.Fatalf("wrong insufficient-space result: %v", err)
	}
	if _, err := os.Stat(plan); !os.IsNotExist(err) {
		t.Fatalf("a rejected check wrote a format plan: %v", err)
	}
	if err := checkSpace(args, "", false); err != nil {
		if strings.HasPrefix(err.Error(), "CINEMA_DISK_REQUIRED ") {
			t.Skip(err)
		}
		t.Fatal(err)
	}
	data, err := os.ReadFile(plan)
	if err != nil {
		t.Fatal(err)
	}
	if got, want := string(data), `{"combined":"18","formats":[["18",10]]}`; got != want {
		t.Errorf("plan = %s, want %s", got, want)
	}
}
