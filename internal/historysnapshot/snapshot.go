// Package historysnapshot reads and writes Fauteuil's authenticated FH1 history.
package historysnapshot

import (
	"bytes"
	"compress/zlib"
	"crypto/aes"
	"crypto/cipher"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"io"
	"math"
	"regexp"
)

const (
	KeySize       = 64
	version       = "FH1"
	maxPlaintext  = 128 << 20
	MaxCiphertext = maxPlaintext + 1<<20
)

var (
	errSnapshot = errors.New("historique YouTube chiffré invalide")
	videoID     = regexp.MustCompile(`^[A-Za-z0-9_-]{11}$`)
)

func Seal(snapshot map[string]float64, key []byte) ([]byte, error) {
	if len(key) != KeySize {
		return nil, errSnapshot
	}
	plain, err := json.Marshal(snapshot)
	if err != nil {
		return nil, err
	}
	if len(plain) > maxPlaintext {
		return nil, errSnapshot
	}
	var compressed bytes.Buffer
	encoder := zlib.NewWriter(&compressed)
	if _, err := encoder.Write(plain); err != nil {
		return nil, err
	}
	if err := encoder.Close(); err != nil {
		return nil, err
	}
	block, err := aes.NewCipher(key[:32])
	if err != nil {
		return nil, err
	}
	padding := aes.BlockSize - compressed.Len()%aes.BlockSize
	data := compressed.Bytes()
	for range padding {
		data = append(data, byte(padding))
	}
	const header = len(version) + aes.BlockSize
	blob := make([]byte, header+len(data), header+len(data)+sha256.Size)
	copy(blob, version)
	iv := blob[len(version):header]
	rand.Read(iv)
	cipher.NewCBCEncrypter(block, iv).CryptBlocks(blob[header:], data)
	return append(blob, signature(key[32:], blob)...), nil
}

func Open(blob, key []byte) (map[string]float64, error) {
	const prefix = len(version) + aes.BlockSize
	if len(key) != KeySize || len(blob) < prefix+aes.BlockSize+sha256.Size || len(blob) > MaxCiphertext ||
		!bytes.HasPrefix(blob, []byte(version)) {
		return nil, errSnapshot
	}
	body, tag := blob[:len(blob)-sha256.Size], blob[len(blob)-sha256.Size:]
	if !hmac.Equal(tag, signature(key[32:], body)) {
		return nil, errSnapshot
	}
	encrypted := body[prefix:]
	if len(encrypted)%aes.BlockSize != 0 {
		return nil, errSnapshot
	}
	block, err := aes.NewCipher(key[:32])
	if err != nil {
		return nil, err
	}
	plain := make([]byte, len(encrypted))
	cipher.NewCBCDecrypter(block, body[len(version):prefix]).CryptBlocks(plain, encrypted)
	padding := int(plain[len(plain)-1])
	if padding == 0 || padding > aes.BlockSize {
		return nil, errSnapshot
	}
	for _, tail := range plain[len(plain)-padding:] {
		if int(tail) != padding {
			return nil, errSnapshot
		}
	}
	decoder, err := zlib.NewReader(bytes.NewReader(plain[:len(plain)-padding]))
	if err != nil {
		return nil, errSnapshot
	}
	defer decoder.Close()
	decoded, err := io.ReadAll(io.LimitReader(decoder, maxPlaintext+1))
	if err != nil || len(decoded) > maxPlaintext {
		return nil, errSnapshot
	}
	snapshot := make(map[string]float64)
	if err := json.Unmarshal(decoded, &snapshot); err != nil {
		return nil, errSnapshot
	}
	for id, watchedAt := range snapshot {
		if !videoID.MatchString(id) || watchedAt <= 0 || math.IsNaN(watchedAt) || math.IsInf(watchedAt, 0) {
			return nil, errSnapshot
		}
	}
	return snapshot, nil
}

func signature(key, message []byte) []byte {
	mac := hmac.New(sha256.New, key)
	_, _ = mac.Write(message)
	return mac.Sum(nil)
}
