// nuevo-servicio genera un repo de servicio Go desde templates/go-service
// (01-plataforma T7, H-PLT-08). Lo invoca `task nuevo-servicio NOMBRE=x`.
//
//	go run ./templates/nuevo-servicio -nombre x [-spec 04-catalogo] [-destino ../x] [-sin-git]
//
// Reemplaza en rutas y contenidos: plantillasvc → x, PLANTILLASVC → X,
// PLANTILLASPEC → spec. Luego `go mod tidy`, `git init -b master` y un primer
// commit. Al final lista lo que falta en plataforma (BD, NATS, stream, include).
package main

import (
	"bytes"
	"errors"
	"flag"
	"fmt"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
)

const (
	tokenSvc   = "plantillasvc"
	tokenMayus = "PLANTILLASVC"
	tokenSpec  = "PLANTILLASPEC"
)

var (
	reNombre    = regexp.MustCompile(`^[a-z][a-z0-9]{1,29}$`)
	reservados  = map[string]bool{"plataforma": true, "contratos": true, "caracterizacion": true, "libs": true, "templates": true, "plantillasvc": true}
	reSpec      = regexp.MustCompile(`^([0-9]{2}-[a-z0-9-]+)?$`)
	errUso      = errors.New("uso")
	plantillaGo = filepath.Join("templates", "go-service")
)

func main() {
	if err := run(os.Args[1:]); err != nil {
		if !errors.Is(err, errUso) {
			fmt.Fprintln(os.Stderr, "ERROR:", err)
		}
		os.Exit(1)
	}
}

func run(args []string) error {
	fl := flag.NewFlagSet("nuevo-servicio", flag.ContinueOnError)
	nombre := fl.String("nombre", "", "nombre del servicio: minúsculas y dígitos (p. ej. catalogo)")
	spec := fl.String("spec", "", "carpeta de la spec en .specs (p. ej. 04-catalogo)")
	destino := fl.String("destino", "", "directorio del repo nuevo (por defecto ../<nombre>, hermano de plataforma)")
	sinGit := fl.Bool("sin-git", false, "no ejecutar git init ni el primer commit")
	if err := fl.Parse(args); err != nil {
		return errUso
	}
	if !reNombre.MatchString(*nombre) || reservados[*nombre] {
		return fmt.Errorf("nombre %q inválido: [a-z][a-z0-9]{1,29}, sin guiones (se usa en paquetes Go, BD y variables), no reservado", *nombre)
	}
	if !reSpec.MatchString(*spec) {
		return fmt.Errorf("spec %q inválida (p. ej. 04-catalogo)", *spec)
	}
	if *destino == "" {
		*destino = filepath.Join("..", *nombre)
	}
	if entradas, err := os.ReadDir(*destino); err == nil && len(entradas) > 0 {
		return fmt.Errorf("%s ya existe y no está vacío", *destino)
	}

	reemplazo := strings.NewReplacer(tokenMayus, strings.ToUpper(*nombre), tokenSvc, *nombre, tokenSpec, *spec)
	n, err := copiar(plantillaGo, *destino, func(s string) string {
		return strings.ReplaceAll(reemplazo.Replace(s), ".specs//", ".specs/")
	})
	if err != nil {
		return err
	}
	fmt.Printf("✔ %d archivos generados en %s\n", n, *destino)

	if err := ejecutar(*destino, "go", "mod", "tidy"); err != nil {
		return fmt.Errorf("go mod tidy (¿existe ../libs-go?): %w", err)
	}
	if err := ejecutar(*destino, "go", "build", "./..."); err != nil {
		return err
	}
	fmt.Println("✔ go mod tidy y go build")

	if !*sinGit {
		for _, a := range [][]string{
			{"init", "-q", "-b", "master"},
			{"add", "-A"},
			{"commit", "-q", "-m", "chore: estructura inicial desde plataforma/templates/go-service"},
		} {
			if err := ejecutar(*destino, "git", a...); err != nil {
				return err
			}
		}
		fmt.Println("✔ git init (master) y primer commit")
	}
	pendientes(*nombre)
	return nil
}

// copiar recorre la plantilla y escribe cada archivo con rutas y contenido
// transformados. Normaliza los finales de línea a LF (.gitattributes).
func copiar(origen, destino string, tr func(string) string) (int, error) {
	n := 0
	err := filepath.WalkDir(origen, func(ruta string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(origen, ruta)
		if err != nil {
			return err
		}
		dst := filepath.Join(destino, tr(rel))
		if d.IsDir() {
			return os.MkdirAll(dst, 0o755)
		}
		b, err := os.ReadFile(ruta)
		if err != nil {
			return err
		}
		b = bytes.ReplaceAll(b, []byte("\r\n"), []byte("\n"))
		n++
		return os.WriteFile(dst, []byte(tr(string(b))), 0o644)
	})
	return n, err
}

func ejecutar(dir, prog string, args ...string) error {
	cmd := exec.Command(prog, args...)
	cmd.Dir = dir
	cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("%s %s: %w", prog, strings.Join(args, " "), err)
	}
	return nil
}

// pendientes revisa qué falta en plataforma para levantar el servicio.
func pendientes(nombre string) {
	mayus := strings.ToUpper(nombre)
	leer := func(p string) string { b, _ := os.ReadFile(p); return string(b) }
	compose, envEj, natsConf := leer("compose.yaml"), leer(".env.example"), leer(filepath.Join("nats", "nats-server.conf"))
	servicios := leer("compose.servicios.yaml")
	checks := []struct {
		ok   bool
		paso string
	}{
		{strings.Contains(compose, " "+nombre+"\n") || strings.Contains(compose, " "+nombre+" "),
			"compose.yaml: agregar " + nombre + " a SV_PG_SERVICIOS y sus SV_PG_" + mayus + "_{OWNER,APP,RELAY}_PASSWORD en postgres.environment"},
		{strings.Contains(envEj, "SV_PG_"+mayus+"_APP_PASSWORD"),
			".env.example: bloque SV_PG_" + mayus + "_* y SV_NATS_" + mayus + "_PASSWORD (luego `task env`; la BD se crea con el volumen vacío: `task down:volumes`)"},
		{strings.Contains(natsConf, "user: "+nombre+","),
			"nats/nats-server.conf: usuario " + nombre + " (publica en sv." + nombre + ".>) y SV_NATS_" + mayus + "_PASSWORD en compose.yaml (nats.environment)"},
		{fileExists(filepath.Join("nats", "streams", mayus+".json")),
			"nats/streams/" + mayus + ".json (sv." + nombre + ".>; `task nats:streams`)"},
		{strings.Contains(servicios, "../"+nombre+"/compose."+nombre+".yaml"),
			"compose.servicios.yaml: include de ../" + nombre + "/compose." + nombre + ".yaml"},
	}
	fmt.Println("\nPendiente en plataforma (y contratos: eventos/" + nombre + "/, openapi/" + nombre + ".v1.yaml):")
	todo := true
	for _, c := range checks {
		marca := "✔"
		if !c.ok {
			marca, todo = "✘", false
		}
		fmt.Printf("  %s %s\n", marca, c.paso)
	}
	if todo {
		fmt.Println("Todo listo: `task up` (plataforma) y luego `task up` y `task e2e` en el repo nuevo.")
	}
	fmt.Println("Remoto: crear sisventas-v2-" + nombre + " en GitHub y `git remote add origin https://github.com/<org>/sisventas-v2-" + nombre + ".git`.")
	fmt.Println("Tras el primer push: proteger master con PR obligatorio y los checks de CI (`go / lint, pruebas (-race, Testcontainers) y govulncheck`, `go / imagen (build, Trivy, GHCR)`, `secretos / gitleaks`); ver plataforma/CLAUDE.md.")
}

func fileExists(p string) bool { _, err := os.Stat(p); return err == nil }
