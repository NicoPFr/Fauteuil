package packaging

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

func TestOAuthResourceKeepsOnlyDesktopClientFields(t *testing.T) {
	dir := t.TempDir()
	input, output := filepath.Join(dir, "client.json"), filepath.Join(dir, "installed.json")
	payload := `{"installed":{"client_id":"test.apps.googleusercontent.com","client_secret":"example","refresh_token":"discard-me"},"web":{"client_secret":"other"}}`
	if err := os.WriteFile(input, []byte(payload), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := CopyDesktopOAuth(input, output); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(output)
	if err != nil {
		t.Fatal(err)
	}
	var result map[string]map[string]string
	if err := json.Unmarshal(data, &result); err != nil {
		t.Fatal(err)
	}
	if len(result) != 1 || len(result["installed"]) != 2 || result["installed"]["client_id"] != "test.apps.googleusercontent.com" ||
		result["installed"]["client_secret"] != "example" {
		t.Fatal("le bundle ne doit recevoir que le client de bureau")
	}
	if err := os.WriteFile(input, []byte(`{"web":{"client_id":"test.apps.googleusercontent.com","client_secret":"example"}}`), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := CopyDesktopOAuth(input, output); err == nil {
		t.Fatal("un client OAuth Web a été accepté")
	}
}

func TestTargetsUsesGoAndMacOSArchitectureNames(t *testing.T) {
	cpus, err := targets("universal")
	if err != nil || len(cpus) != 2 || cpus[0] != (target{"arm64", "arm64"}) || cpus[1] != (target{"x86_64", "amd64"}) {
		t.Fatalf("architectures universelles incorrectes: %v, %v", cpus, err)
	}
	if _, err := targets("386"); err == nil {
		t.Fatal("architecture non prise en charge acceptée")
	}
}
