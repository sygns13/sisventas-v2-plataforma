package httpapi_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/sygns13/sisventas-v2-libs-go/httpx"
	"github.com/sygns13/sisventas-v2-libs-go/tenant"

	httpapi "github.com/sygns13/sisventas-v2-plantillasvc/internal/adaptadores/http"
	"github.com/sygns13/sisventas-v2-plantillasvc/internal/aplicacion"
	"github.com/sygns13/sisventas-v2-plantillasvc/internal/dominio"
)

// casosFalsos guarda los pings en memoria, por tenant.
type casosFalsos struct {
	pings map[uuid.UUID]map[uuid.UUID]dominio.Ping
}

func (f *casosFalsos) Registrar(ctx context.Context, mensaje string) (dominio.Ping, error) {
	p, err := dominio.NuevoPing(mensaje, time.Now())
	if err != nil {
		return p, err
	}
	tid, _ := tenant.From(ctx)
	if f.pings[tid] == nil {
		f.pings[tid] = map[uuid.UUID]dominio.Ping{}
	}
	f.pings[tid][p.ID] = p
	return p, nil
}

func (f *casosFalsos) Obtener(ctx context.Context, id uuid.UUID) (dominio.Ping, error) {
	tid, _ := tenant.From(ctx)
	p, ok := f.pings[tid][id]
	if !ok {
		return p, aplicacion.ErrNoEncontrado
	}
	return p, nil
}

func servidor(t *testing.T, cabecera bool) *httptest.Server {
	t.Helper()
	c := &casosFalsos{pings: map[uuid.UUID]map[uuid.UUID]dominio.Ping{}}
	srv := httptest.NewServer(httpx.Handler(httpx.Config{},
		httpapi.Rutas(c, httpapi.Opciones{TenantCabecera: cabecera})))
	t.Cleanup(srv.Close)
	return srv
}

func pedir(t *testing.T, metodo, url, tenantID, cuerpo string) *http.Response {
	t.Helper()
	req, err := http.NewRequestWithContext(t.Context(), metodo, url, strings.NewReader(cuerpo))
	if err != nil {
		t.Fatal(err)
	}
	if tenantID != "" {
		req.Header.Set(httpapi.CabeceraTenant, tenantID)
	}
	res, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = res.Body.Close() })
	return res
}

func TestRutas(t *testing.T) {
	srv := servidor(t, true)
	base := srv.URL + httpapi.Prefijo + "/pings"
	tA, tB := uuid.NewString(), uuid.NewString()

	res := pedir(t, http.MethodPost, base, tA, `{"mensaje":"hola"}`)
	if res.StatusCode != http.StatusCreated {
		t.Fatalf("POST = %d, se esperaba 201", res.StatusCode)
	}
	var p struct {
		PingID       uuid.UUID `json:"pingId"`
		Mensaje      string    `json:"mensaje"`
		RegistradoEn time.Time `json:"registradoEn"`
	}
	if err := json.NewDecoder(res.Body).Decode(&p); err != nil {
		t.Fatal(err)
	}
	if p.Mensaje != "hola" || p.PingID == uuid.Nil || p.RegistradoEn.IsZero() {
		t.Fatalf("respuesta inesperada %+v", p)
	}
	if loc := res.Header.Get("Location"); loc != httpapi.Prefijo+"/pings/"+p.PingID.String() {
		t.Errorf("Location = %q", loc)
	}

	casos := []struct {
		nombre, metodo, url, tenant, cuerpo string
		estado                              int
	}{
		{"GET mismo tenant", http.MethodGet, base + "/" + p.PingID.String(), tA, "", http.StatusOK},
		{"GET otro tenant", http.MethodGet, base + "/" + p.PingID.String(), tB, "", http.StatusNotFound},
		{"GET id inválido", http.MethodGet, base + "/no-es-uuid", tA, "", http.StatusNotFound},
		{"sin tenant", http.MethodGet, base + "/" + p.PingID.String(), "", "", http.StatusUnauthorized},
		{"tenant inválido", http.MethodPost, base, "x", `{"mensaje":"hola"}`, http.StatusUnauthorized},
		{"JSON inválido", http.MethodPost, base, tA, `{`, http.StatusBadRequest},
		{"campo desconocido", http.MethodPost, base, tA, `{"mensaje":"a","otro":1}`, http.StatusBadRequest},
		{"sin mensaje", http.MethodPost, base, tA, `{}`, http.StatusUnprocessableEntity},
		{"mensaje vacío", http.MethodPost, base, tA, `{"mensaje":""}`, http.StatusUnprocessableEntity},
	}
	for _, c := range casos {
		t.Run(c.nombre, func(t *testing.T) {
			res := pedir(t, c.metodo, c.url, c.tenant, c.cuerpo)
			if res.StatusCode != c.estado {
				t.Fatalf("estado = %d, se esperaba %d", res.StatusCode, c.estado)
			}
			if c.estado >= 400 && res.Header.Get("Content-Type") != "application/problem+json" {
				t.Errorf("Content-Type = %q, se esperaba application/problem+json", res.Header.Get("Content-Type"))
			}
		})
	}
}

// Sin TenantCabecera (producción), la cabecera se ignora: 401.
func TestRutas_SinCabeceraDeTenant(t *testing.T) {
	srv := servidor(t, false)
	res := pedir(t, http.MethodPost, srv.URL+httpapi.Prefijo+"/pings", uuid.NewString(), `{"mensaje":"hola"}`)
	if res.StatusCode != http.StatusUnauthorized {
		t.Fatalf("estado = %d, se esperaba 401", res.StatusCode)
	}
}
