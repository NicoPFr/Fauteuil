package distribution

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"
)

type service struct {
	base    *url.URL
	headers http.Header
	client  *http.Client
}

func newService(address string, headers http.Header) (service, error) {
	base, err := url.Parse(address)
	if err != nil || base.Scheme != "https" || base.Hostname() == "" || base.User != nil ||
		base.RawQuery != "" || base.ForceQuery || base.Fragment != "" {
		return service{}, errors.New("l’adresse de synchronisation doit être en HTTPS et sans identifiants")
	}
	if headers == nil {
		headers = make(http.Header)
	}
	return service{base, headers, &http.Client{
		Timeout:       30 * time.Second,
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}}, nil
}

func (s service) request(ctx context.Context, method, endpoint string, query url.Values, input, result any) (http.Header, error) {
	address := s.base.JoinPath(endpoint)
	address.RawQuery = query.Encode()
	var body io.Reader
	if input != nil {
		data, err := json.Marshal(input)
		if err != nil {
			return nil, err
		}
		body = bytes.NewReader(data)
	}
	request, err := http.NewRequestWithContext(ctx, method, address.String(), body)
	if err != nil {
		return nil, fmt.Errorf("requête de synchronisation invalide (%s)", endpoint)
	}
	request.Header = s.headers.Clone()
	request.Header.Set("Accept", "application/json")
	if input != nil {
		request.Header.Set("Content-Type", "application/json")
	}
	response, err := s.client.Do(request)
	if err != nil {
		return nil, fmt.Errorf("connexion impossible (%s %s)", method, endpoint)
	}
	defer func() { _ = response.Body.Close() }()
	if response.StatusCode < 200 || response.StatusCode >= 300 {
		return nil, fmt.Errorf("HTTP %d (%s %s)", response.StatusCode, method, endpoint)
	}
	if result != nil {
		payload, err := readLimited(response.Body, 16<<20)
		if err != nil {
			return nil, fmt.Errorf("lire la réponse (%s %s): %w", method, endpoint, err)
		}
		if err := json.Unmarshal(payload, result); err != nil {
			return nil, fmt.Errorf("réponse JSON invalide (%s %s)", method, endpoint)
		}
	}
	return response.Header, nil
}

func (s service) list(ctx context.Context, endpoint string, query url.Values) ([]map[string]any, error) {
	if query == nil {
		query = make(url.Values)
	}
	var result []map[string]any
	for {
		start := len(result)
		query.Set("range", fmt.Sprintf("%d-%d", start, start+99))
		var batch []map[string]any
		headers, err := s.request(ctx, http.MethodGet, endpoint, query, nil, &batch)
		if err != nil {
			return nil, err
		}
		span, size, _ := strings.Cut(headers.Get("Content-Range"), "/")
		first, _, hasRange := strings.Cut(strings.TrimPrefix(span, "items "), "-")
		if offset, err := strconv.Atoi(first); hasRange && err == nil && len(batch) > 0 && offset != start {
			return nil, errors.New("la pagination du service ne progresse pas")
		}
		result = append(result, batch...)
		total, err := strconv.Atoi(size)
		if len(batch) == 0 || (err == nil && len(result) >= total) || (err != nil && len(batch) < 100) {
			return result, nil
		}
	}
}

func required(name string) (string, error) {
	value := os.Getenv(name)
	if value == "" {
		return "", fmt.Errorf("%s doit être configuré", name)
	}
	return value, nil
}

// SyncDependencyTrack sends the two release SBOMs for asynchronous processing.
func SyncDependencyTrack(ctx context.Context, directory, tag string, log io.Writer) error {
	address := os.Getenv("DTRACK_URL")
	if address == "" {
		_, _ = fmt.Fprintln(log, "Dependency-Track ignoré. DTRACK_URL est absent.")
		return nil
	}
	key, err := required("DTRACK_API_KEY")
	if err != nil {
		return err
	}
	repo, err := required("GITHUB_REPOSITORY")
	if err != nil {
		return err
	}
	api, err := newService(address, http.Header{"X-Api-Key": {key}})
	if err != nil {
		return err
	}
	packages, err := readReleasePackages(directory, tag)
	if err != nil {
		return err
	}
	for _, p := range packages {
		input := map[string]any{
			"autoCreate": true, "projectName": repo, "projectVersion": p.versionKey(),
			"bom": base64.StdEncoding.EncodeToString(p.bom),
		}
		var reply struct {
			Token string `json:"token"`
		}
		if _, err := api.request(ctx, http.MethodPut, "api/v1/bom", nil, input, &reply); err != nil {
			return err
		}
		if !uuid.MatchString(reply.Token) {
			return errors.New("Dependency-Track n’a pas confirmé le dépôt")
		}
		_, _ = fmt.Fprintf(log, "Dependency-Track a accepté %s.\n", p.bomName)
	}
	return nil
}

func positiveID(key string) (int, error) {
	value, err := required(key)
	if err != nil {
		return 0, err
	}
	id, err := strconv.Atoi(value)
	if err != nil || id < 1 {
		return 0, fmt.Errorf("%s doit être un identifiant positif", key)
	}
	return id, nil
}

// SyncGLPI links the distribution and both release variants to the configured project.
func SyncGLPI(ctx context.Context, directory, tag string, log io.Writer) error {
	address := os.Getenv("GLPI_API_URL")
	if address == "" {
		_, _ = fmt.Fprintln(log, "GLPI ignoré. GLPI_API_URL est absent.")
		return nil
	}
	software, err := positiveID("GLPI_SOFTWARE_ID")
	if err != nil {
		return err
	}
	project, err := positiveID("GLPI_PROJECT_ID")
	if err != nil {
		return err
	}
	key, err := required("GLPI_USER_TOKEN")
	if err != nil {
		return err
	}
	repo, err := required("GITHUB_REPOSITORY")
	if err != nil {
		return err
	}
	server, err := required("GITHUB_SERVER_URL")
	if err != nil {
		return err
	}
	headers := make(http.Header)
	headers.Set("Authorization", "user_token "+key)
	if appKey := os.Getenv("GLPI_APP_TOKEN"); appKey != "" {
		headers.Set("App-Token", appKey)
	}
	api, err := newService(address, headers)
	if err != nil {
		return err
	}
	packages, err := readReleasePackages(directory, tag)
	if err != nil {
		return err
	}
	releases := strings.TrimRight(server, "/") + "/" + repo + "/releases"
	ctx, cancel := context.WithTimeout(ctx, 5*time.Minute)
	defer cancel()
	return syncGLPISession(ctx, api, packages, project, software, releases, log)
}

func syncGLPISession(ctx context.Context, api service, packages []releasePackage, project, software int, releases string, log io.Writer) (err error) {
	var session struct {
		Token string `json:"session_token"`
	}
	if _, err := api.request(ctx, http.MethodGet, "initSession", nil, nil, &session); err != nil {
		return err
	}
	if session.Token == "" {
		return errors.New("GLPI n’a pas retourné de session")
	}
	api.headers = api.headers.Clone()
	api.headers.Del("Authorization")
	api.headers.Set("Session-Token", session.Token)
	defer func() {
		end, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
		defer cancel()
		if _, closeErr := api.request(end, http.MethodGet, "killSession", nil, nil, nil); closeErr != nil {
			err = errors.Join(err, closeErr)
		}
	}()

	versions, err := api.list(ctx, fmt.Sprintf("Software/%d/SoftwareVersion", software), nil)
	if err != nil {
		return err
	}
	known := make(map[string]bool)
	for _, version := range versions {
		if name, ok := version["name"].(string); ok {
			known[name] = true
		}
	}
	if _, err := api.request(ctx, http.MethodGet, fmt.Sprintf("Project/%d", project), nil, nil, nil); err != nil {
		return err
	}
	if err := linkGLPIProject(ctx, api, project, software); err != nil {
		return err
	}
	for _, p := range packages {
		if !known[p.versionKey()] {
			comment := fmt.Sprintf("GitHub: %s/tag/%s\nSBOM: %s/download/%s/%s\nBuild: %s\nSHA-256 (ZIP): %s\nSHA-256 (Cinema): %s",
				releases, p.tag, releases, p.tag, p.bomName, p.build, p.archiveSHA, p.cinemaSHA)
			input := map[string]any{"input": map[string]any{
				"softwares_id": software, "name": p.versionKey(), "comment": comment,
			}}
			if _, err := api.request(ctx, http.MethodPost, "SoftwareVersion", nil, input, nil); err != nil {
				return err
			}
		}
		_, _ = fmt.Fprintf(log, "GLPI associe %s au logiciel %d et au projet %d.\n", p.bomName, software, project)
	}
	return nil
}

func linkGLPIProject(ctx context.Context, api service, project, software int) error {
	link := map[string]any{"projects_id": project, "itemtype": "Software", "items_id": software}
	query := make(url.Values, len(link))
	for key, value := range link {
		query.Set("searchText["+key+"]", fmt.Sprint(value))
	}
	isLinked := func() (bool, error) {
		items, err := api.list(ctx, "Item_Project", query)
		for _, item := range items {
			if fmt.Sprint(item["projects_id"]) == strconv.Itoa(project) &&
				item["itemtype"] == "Software" && fmt.Sprint(item["items_id"]) == strconv.Itoa(software) {
				return true, nil
			}
		}
		return false, err
	}
	linked, err := isLinked()
	if err != nil || linked {
		return err
	}
	if _, err := api.request(ctx, http.MethodPost, "Item_Project", nil, map[string]any{"input": link}, nil); err != nil {
		// Another release can add the same association before the POST is handled.
		if linked, _ := isLinked(); !linked {
			return err
		}
	}
	return nil
}
