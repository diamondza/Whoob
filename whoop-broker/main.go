package main

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base32"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const (
	authorizationURL = "https://api.prod.whoop.com/oauth/oauth2/auth"
	tokenURL         = "https://api.prod.whoop.com/oauth/oauth2/token"
	redirectURI      = "com.tata.whoop://oauth/whoop"
	scopes           = "offline read:sleep read:recovery read:cycles read:workout read:body_measurement"
	ticketLifetime   = 10 * time.Minute
)

type broker struct {
	id, secret, tokenURL string
	http                 *http.Client
}

func (b broker) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	})
	mux.HandleFunc("POST /v1/whoop/connect", b.begin)
	mux.HandleFunc("POST /v1/whoop/exchange", b.exchange)
	mux.HandleFunc("POST /v1/whoop/refresh", b.refresh)
	return mux
}

func (b broker) begin(w http.ResponseWriter, _ *http.Request) {
	random := make([]byte, 5)
	if _, err := rand.Read(random); err != nil {
		reply(w, 503, map[string]string{"error": "temporarily_unavailable"})
		return
	}

	state := base32.StdEncoding.EncodeToString(random)
	claim := state + "." + strconv.FormatInt(time.Now().Add(ticketLifetime).Unix(), 10)
	urlQuery := url.Values{
		"client_id": {b.id}, "redirect_uri": {redirectURI}, "response_type": {"code"},
		"scope": {scopes}, "state": {state},
	}
	reply(w, 200, map[string]string{
		"authorization_url": authorizationURL + "?" + urlQuery.Encode(),
		"state":             state,
		"ticket":            claim + "." + b.sign(claim),
	})
}

func (b broker) sign(claim string) string {
	mac := hmac.New(sha256.New, []byte(b.secret))
	mac.Write([]byte("geniemax-whoop-oauth-v1:" + claim))
	return base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
}

func (b broker) validTicket(ticket, state string) bool {
	parts := strings.Split(ticket, ".")
	if len(parts) != 3 || len(state) != 8 || parts[0] != state {
		return false
	}
	expires, err := strconv.ParseInt(parts[1], 10, 64)
	return err == nil && time.Now().Unix() < expires &&
		hmac.Equal([]byte(parts[2]), []byte(b.sign(parts[0]+"."+parts[1])))
}

type exchangeInput struct {
	Code   string `json:"code"`
	State  string `json:"state"`
	Ticket string `json:"ticket"`
}

func (b broker) exchange(w http.ResponseWriter, r *http.Request) {
	var input exchangeInput
	if !readJSON(w, r, &input) || input.Code == "" || !b.validTicket(input.Ticket, input.State) {
		reply(w, 400, map[string]string{"error": "invalid_authorization"})
		return
	}
	b.token(w, r, url.Values{
		"grant_type": {"authorization_code"}, "code": {input.Code}, "redirect_uri": {redirectURI},
	})
}

type refreshInput struct {
	RefreshToken string `json:"refresh_token"`
}

func (b broker) refresh(w http.ResponseWriter, r *http.Request) {
	var input refreshInput
	if !readJSON(w, r, &input) || input.RefreshToken == "" {
		reply(w, 400, map[string]string{"error": "invalid_request"})
		return
	}
	b.token(w, r, url.Values{
		"grant_type": {"refresh_token"}, "refresh_token": {input.RefreshToken}, "scope": {"offline"},
	})
}

type tokenResponse struct {
	AccessToken  string `json:"access_token,omitempty"`
	RefreshToken string `json:"refresh_token,omitempty"`
	ExpiresIn    int64  `json:"expires_in,omitempty"`
	Error        string `json:"error,omitempty"`
}

func (b broker) token(w http.ResponseWriter, r *http.Request, form url.Values) {
	form.Set("client_id", b.id)
	form.Set("client_secret", b.secret)
	request, err := http.NewRequestWithContext(r.Context(), http.MethodPost, b.tokenURL, strings.NewReader(form.Encode()))
	if err != nil {
		reply(w, 502, map[string]string{"error": "upstream_unavailable"})
		return
	}
	request.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	request.Header.Set("Accept", "application/json")

	response, err := b.http.Do(request)
	if err != nil {
		reply(w, 502, map[string]string{"error": "upstream_unavailable"})
		return
	}
	defer response.Body.Close()
	var tokens tokenResponse
	err = json.NewDecoder(io.LimitReader(response.Body, 64<<10)).Decode(&tokens)
	switch {
	case err == nil && tokens.Error == "invalid_grant":
		reply(w, 401, map[string]string{"error": "invalid_grant"})
	case response.StatusCode == http.StatusTooManyRequests:
		reply(w, 429, map[string]string{"error": "rate_limited"})
	case err != nil || response.StatusCode != 200 || tokens.AccessToken == "" || tokens.ExpiresIn <= 0:
		reply(w, 502, map[string]string{"error": "upstream_unavailable"})
	default:
		tokens.Error = ""
		reply(w, 200, tokens)
	}
}

func readJSON(w http.ResponseWriter, r *http.Request, dst any) bool {
	decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 16<<10))
	decoder.DisallowUnknownFields()
	if err := decoder.Decode(dst); err != nil {
		return false
	}
	return errors.Is(decoder.Decode(new(any)), io.EOF)
}

func reply(w http.ResponseWriter, status int, body any) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(body)
}

func credentials() (string, string, error) {
	id, secret := os.Getenv("WHOOP_CLIENT_ID"), os.Getenv("WHOOP_CLIENT_SECRET")
	if id != "" && secret != "" {
		return id, secret, nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", "", err
	}
	path := filepath.Join(home, ".config", "geniemax", "whoop.env")
	info, err := os.Stat(path)
	if err != nil || info.Mode().Perm()&0o077 != 0 || !info.Mode().IsRegular() {
		return "", "", errors.New("configure WHOOP credentials or set both WHOOP environment variables")
	}
	file, err := os.ReadFile(path)
	if err != nil {
		return "", "", errors.New("could not read the WHOOP credential file")
	}
	for _, line := range strings.Split(string(file), "\n") {
		name, value, _ := strings.Cut(line, "=")
		switch name {
		case "WHOOP_CLIENT_ID":
			id = strings.TrimSpace(value)
		case "WHOOP_CLIENT_SECRET":
			secret = strings.TrimSpace(value)
		}
	}
	if id == "" || secret == "" {
		return "", "", errors.New("WHOOP client ID and secret are required")
	}
	return id, secret, nil
}

func main() {
	id, secret, err := credentials()
	if err != nil {
		log.Fatal(err)
	}
	address := os.Getenv("GENIEMAX_WHOOP_ADDR")
	if address == "" {
		address = "127.0.0.1:8791"
	}
	b := broker{
		id: id, secret: secret, tokenURL: tokenURL,
		http: &http.Client{
			Timeout: 12 * time.Second,
			CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
				return http.ErrUseLastResponse
			},
		},
	}
	server := &http.Server{
		Addr: address, Handler: b.routes(),
		ReadHeaderTimeout: 4 * time.Second, ReadTimeout: 8 * time.Second, WriteTimeout: 15 * time.Second,
		IdleTimeout: 30 * time.Second, MaxHeaderBytes: 8 << 10,
	}
	log.Print(fmt.Sprintf("GenieMax WHOOP broker listening on %s", address))
	if err := server.ListenAndServe(); err != nil && !errors.Is(err, context.Canceled) {
		log.Fatal(err)
	}
}
