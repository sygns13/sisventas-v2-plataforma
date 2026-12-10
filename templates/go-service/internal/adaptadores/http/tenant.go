package httpapi

import (
	"net/http"

	"github.com/google/uuid"

	"github.com/sygns13/sisventas-v2-libs-go/problem"
	"github.com/sygns13/sisventas-v2-libs-go/tenant"
)

// CabeceraTenant: tenant de desarrollo. TEMPORAL: solo con
// SV_TENANT_CABECERA=true (local/ci) mientras no existe auth; se elimina en
// 02-identidad T6, cuando el tenant sale del JWT (ADR-005, ADR-019).
const CabeceraTenant = "X-Tenant-Id"

// TenantDeCabecera fija el tenant desde CabeceraTenant si es un UUID válido.
// Nunca se monta en producción (main lo impide).
func TenantDeCabecera(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if id, err := uuid.Parse(r.Header.Get(CabeceraTenant)); err == nil && id != uuid.Nil {
			r = r.WithContext(tenant.With(r.Context(), id))
		}
		next.ServeHTTP(w, r)
	})
}

// RequiereTenant responde 401 si la petición no trae tenant (auth o cabecera
// de desarrollo).
func RequiereTenant(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if _, ok := tenant.From(r.Context()); !ok {
			problem.Write(w, r, problem.Unauthorized("Se requiere autenticación."))
			return
		}
		next.ServeHTTP(w, r)
	})
}
