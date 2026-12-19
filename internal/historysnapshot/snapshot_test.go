package historysnapshot

import (
	"bytes"
	"encoding/base64"
	"maps"
	"testing"
)

func TestSnapshotReadsLegacyCommonCryptoFormat(t *testing.T) {
	// Fixed AES-CBC, zlib and HMAC fixture generated with OpenSSL using
	// the original FH1 byte layout and a deterministic test key and IV.
	const fixture = "RkgxAAECAwQFBgcICQoLDA0OD99LLdS+ogaZdX0YqRxY/DUZgL0WhgeJpPwWdQnGBu9DXjtzZpjvF/p5ZYf/G0nmIEsMHvm6igD2OSpihtHtr9w="
	key := make([]byte, KeySize)
	for i := range key {
		key[i] = byte(i)
	}
	data, err := base64.StdEncoding.DecodeString(fixture)
	if err != nil {
		t.Fatal(err)
	}
	legacy, err := Open(data, key)
	expected := map[string]float64{"AbcAAAAAAAA": 1795158001.25}
	if err != nil || !maps.Equal(legacy, expected) {
		t.Fatalf("ancien historique: %v, %v", legacy, err)
	}
	current, err := Seal(legacy, key)
	if err != nil || bytes.Equal(current, data) {
		t.Fatalf("chiffrement de l’instantané: %v", err)
	}
	watches, err := Open(current, key)
	if err != nil || !maps.Equal(watches, expected) {
		t.Fatalf("nouvel historique: %v, %v", watches, err)
	}
	for i := range data {
		altered := bytes.Clone(data)
		altered[i] ^= 0x80
		if _, err := Open(altered, key); err == nil {
			t.Fatalf("octet altéré accepté à l’index %d", i)
		}
	}
}
