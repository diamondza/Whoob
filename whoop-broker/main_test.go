package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"testing"
)

func TestAuthorizationAndRefresh(t *testing.T) {
	var grants []string
	upstream := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if err := r.ParseForm(); err != nil {
			t.Errorf("invalid form: %v", err)
		}
		if r.Form.Get("client_id") != "test-client" || r.Form.Get("client_secret") != "server-only" {
			t.Error("missing server-side credentials")
		}
		switch grant := r.Form.Get("grant_type"); grant {
		case "authorization_code":
			if r.Form.Get("code") != "test-code" || r.Form.Get("redirect_uri") != redirectURI {
				t.Error("incorrect exchange")
			}
			grants = append(grants, grant)
		case "refresh_token":
			if r.Form.Get("refresh_token") != "first-refresh" || r.Form.Get("scope") != "offline" {
				t.Error("incorrect refresh")
			}
			grants = append(grants, grant)
		default:
			t.Error("unexpected grant")
		}
		_, _ = io.WriteString(w, `{"access_token":"access","refresh_token":"rotated","expires_in":3600}`)
	}))
	defer upstream.Close()

	handler := broker{id: "test-client", secret: "server-only", tokenURL: upstream.URL, http: upstream.Client()}.routes()
	post := func(path string, body any) *httptest.ResponseRecorder {
		raw, _ := json.Marshal(body)
		response := httptest.NewRecorder()
		handler.ServeHTTP(response, httptest.NewRequest(http.MethodPost, path, bytes.NewReader(raw)))
		return response
	}
	opened := post("/v1/whoop/connect", nil)
	var authorization map[string]string
	if opened.Code != 200 || json.Unmarshal(opened.Body.Bytes(), &authorization) != nil {
		t.Fatal("authorization failed")
	}
	authURL, err := url.Parse(authorization["authorization_url"])
	if err != nil || authURL.Host != "api.prod.whoop.com" ||
		authURL.Query().Get("state") != authorization["state"] || len(authorization["state"]) != 8 ||
		authURL.Query().Get("redirect_uri") != redirectURI || authURL.Query().Get("scope") != scopes ||
		authURL.Query().Has("client_secret") {
		t.Fatal("incorrect WHOOP authorization URL")
	}

	exchange := exchangeInput{Code: "test-code", State: authorization["state"], Ticket: authorization["ticket"]}
	tampered := exchange
	tampered.Ticket += "x"
	if response := post("/v1/whoop/exchange", tampered); response.Code != 400 {
		t.Fatalf("tampered ticket status = %d", response.Code)
	}
	if response := post("/v1/whoop/exchange", exchange); response.Code != 200 {
		t.Fatalf("valid exchange status = %d", response.Code)
	}
	refreshed := post("/v1/whoop/refresh", refreshInput{RefreshToken: "first-refresh"})
	var tokens tokenResponse
	if refreshed.Code != 200 || json.Unmarshal(refreshed.Body.Bytes(), &tokens) != nil || tokens.RefreshToken != "rotated" {
		t.Fatal("refresh token was not rotated")
	}
	if len(grants) != 2 {
		t.Fatalf("upstream calls = %d", len(grants))
	}
}
