<#
.SYNOPSIS
  Verifica que toda ruta de API del borde pase por ForwardAuth (02-identidad design §3, R143, R144).
.DESCRIPTION
  Regla: todo router de Traefik cuya regla tome /api (PathPrefix(`/api…`) o Path(`/api…`)) o Path(`/graphql`)
  debe tener sv-forwardauth entre sus middlewares, y sv-ratelimit antes (el rate limit también cuenta los 401).
  /graphql lleva además sv-graphql-cuerpo (64 KB, R166) y solo admite POST (R536). /graphql/ws va sin ForwardAuth a
  propósito (design §3), y por eso solo puede admitir el handshake: Method(`GET`) y cabeceras Upgrade y Connection
  (13-graphql-lectura T3).
  Fuentes:
  - labels de los servicios del compose: JSON de `docker compose ... --profile '*' config --format json`, por la
    entrada estándar o con -Json (lo arma `task borde:verificar`); se omite con -SoloDinamico (CI de plataforma,
    sin los repos hermanos que incluye el compose);
  - routers del file provider (traefik/dinamico/*.yml; formato fijo: `routers:` > nombre > rule/middlewares).
  Sale con 1 si una ruta incumple. Compatible con Windows PowerShell 5.1 y pwsh 7.
#>
[CmdletBinding()]
param(
    [string]$Json,
    [string]$Dinamico,
    [switch]$SoloDinamico
)
$ErrorActionPreference = 'Stop'
# PS 5.1: $PSScriptRoot no existe aún en los valores por defecto de param()
if (-not $Dinamico) {
    $raiz = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
    $Dinamico = Join-Path (Join-Path $raiz 'traefik') 'dinamico'
}

$reglaApi = '(PathPrefix|Path)\(`/api(/|`)|Path\(`/graphql`\)'

# @{ origen; router; regla; middlewares (en orden, sin @file) }
$routers = New-Object System.Collections.Generic.List[object]

if ($SoloDinamico) { $servicios = @() }
else {
    if (-not $Json) { $Json = [Console]::In.ReadToEnd() }
    if (-not $Json.Trim()) { throw 'Sin JSON de compose (docker compose ... config --format json)' }
    $servicios = @(($Json | ConvertFrom-Json).services.PSObject.Properties)
}
foreach ($svc in $servicios) {
    $labels = $svc.Value.labels
    if (-not $labels) { continue }
    $mapa = @{}
    foreach ($l in $labels.PSObject.Properties) { $mapa[$l.Name] = [string]$l.Value }
    foreach ($k in @($mapa.Keys)) {
        if ($k -match '^traefik\.http\.routers\.([^.]+)\.rule$') {
            $r = $Matches[1]
            $mw = @()
            if ($mapa.ContainsKey("traefik.http.routers.$r.middlewares")) {
                $mw = @($mapa["traefik.http.routers.$r.middlewares"] -split ',' | ForEach-Object { ($_.Trim() -replace '@file$', '') })
            }
            $routers.Add([pscustomobject]@{ Origen = "compose:$($svc.Name)"; Router = $r; Regla = $mapa[$k]; Middlewares = $mw })
        }
    }
}

foreach ($f in Get-ChildItem -Path $Dinamico -Filter '*.yml') {
    $enRouters = $false
    $actual = $null
    foreach ($linea in Get-Content -LiteralPath $f.FullName -Encoding UTF8) {
        if ($linea -match '^  routers:\s*$') { $enRouters = $true; continue }
        if ($linea -match '^  \S') { $enRouters = $false; $actual = $null; continue }
        if (-not $enRouters) { continue }
        if ($linea -match '^    ([A-Za-z0-9_-]+):\s*$') {
            $actual = [pscustomobject]@{ Origen = "file:$($f.Name)"; Router = $Matches[1]; Regla = ''; Middlewares = @() }
            $routers.Add($actual)
        }
        elseif ($actual -and $linea -match '^      rule:\s*(.+)$') { $actual.Regla = $Matches[1] }
        elseif ($actual -and $linea -match '^      middlewares:\s*\[(.*)\]') {
            $actual.Middlewares = @($Matches[1] -split ',' | ForEach-Object { ($_.Trim() -replace '@file$', '') } | Where-Object { $_ })
        }
    }
}

$fallas = 0
$revisados = 0
foreach ($r in $routers) {
    if ($r.Regla -match 'Path(Prefix)?\(`/graphql/ws') {
        $soloWs = $r.Regla -match '&& Method\(`GET`\)' -and $r.Regla -match '&& HeaderRegexp\(`Upgrade`, `\(\?i\)\^websocket\$`\)' -and $r.Regla.Contains('&& HeaderRegexp(`Connection`, `(?i)(^|,)\s*upgrade\s*(,|$)`)') -and $r.Regla -notmatch '\|\|'
        if ($soloWs) { Write-Host "[OK]    $($r.Origen) router $($r.Router) solo admite WebSocket" }
        else { Write-Host "[FALLA] $($r.Origen) router $($r.Router) sin ForwardAuth y admite más que el handshake WebSocket"; $fallas++ }
        continue
    }
    if ($r.Regla -notmatch $reglaApi) { continue }
    $revisados++
    $iFa = [array]::IndexOf([string[]]$r.Middlewares, 'sv-forwardauth')
    $iRl = [array]::IndexOf([string[]]$r.Middlewares, 'sv-ratelimit')
    $nombre = "$($r.Origen) router $($r.Router) [$($r.Middlewares -join ', ')]"
    if ($iFa -lt 0) { Write-Host "[FALLA] $nombre sin sv-forwardauth"; $fallas++ }
    elseif ($iRl -lt 0 -or $iRl -gt $iFa) { Write-Host "[FALLA] $nombre sv-ratelimit debe ir antes de sv-forwardauth"; $fallas++ }
    elseif ($r.Regla -match 'Path\(`/graphql`\)' -and $r.Middlewares -notcontains 'sv-graphql-cuerpo') { Write-Host "[FALLA] $nombre sin sv-graphql-cuerpo"; $fallas++ }
    elseif ($r.Regla -match 'Path\(`/graphql`\)' -and ($r.Regla -notmatch '&& Method\(`POST`\)' -or $r.Regla -match '\|\|')) { Write-Host "[FALLA] $nombre admite más que POST"; $fallas++ }
    else { Write-Host "[OK]    $nombre" }
}
if ($revisados -eq 0) { Write-Host '[FALLA] ningún router de /api o /graphql encontrado'; exit 1 }
if ($fallas -gt 0) { Write-Host "borde: $fallas ruta(s) sin ForwardAuth o con el orden incorrecto"; exit 1 }
Write-Host "borde: $revisados ruta(s) de API con sv-ratelimit + sv-forwardauth"
