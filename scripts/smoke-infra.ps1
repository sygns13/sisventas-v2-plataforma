<#
.SYNOPSIS
  Prueba de humo del perfil infra + observabilidad (01-plataforma T2).
.DESCRIPTION
  Verifica: (1) contenedores healthy; (2) por servicio, el rol _app conecta,
  lee y NO puede hacer DDL ni conectarse a otra database, _app sin BYPASSRLS, _relay con BYPASSRLS,
  _owner con DDL; (3) los streams de nats/streams existen; (4) solo se publican los puertos permitidos;
  (5) Grafana responde por HTTPS con certificado de confianza. Sale con código 1 si algo falla.
  No imprime contraseñas. Compatible con Windows PowerShell 5.1 y pwsh 7.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$raiz = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
Set-Location $raiz

# ------------------------------------------------------------ utilidades
function Read-DotEnv {
    param([string]$Ruta)
    $h = @{}
    foreach ($l in Get-Content $Ruta) {
        if ($l -match '^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$') { $h[$Matches[1]] = $Matches[2] }
    }
    $h
}
$envv = Read-DotEnv (Join-Path $raiz '.env')
# Como docker compose: una variable del entorno del proceso prevalece sobre .env
foreach ($k in @($envv.Keys)) {
    $v = [Environment]::GetEnvironmentVariable($k)
    if ($v) { $envv[$k] = $v }
}

$composeArgs = @('compose', '--env-file', 'versions.env', '--env-file', '.env', '-f', 'compose.yaml')
$publica = ($envv['SV_PUBLICAR_PUERTOS'] -ne '0')
if ($publica) { $composeArgs += @('-f', 'compose.puertos.yaml') }

$script:fallas = 0
function Write-Check {
    param([string]$Nombre, [bool]$Ok, [string]$Detalle = '')
    if ($Ok) { Write-Host ("[OK]    {0} {1}" -f $Nombre, $Detalle) }
    else { Write-Host ("[FALLA] {0} {1}" -f $Nombre, $Detalle) -ForegroundColor Red; $script:fallas++ }
}

# Ejecuta un comando nativo y devuelve @{Code; Out} (stdout+stderr), sin que stderr corte el script.
function Invoke-Nativo {
    param([string]$Exe, [string[]]$Argumentos)
    $prev = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { $out = & $Exe @Argumentos 2>&1 | ForEach-Object { "$_" } }
    finally { $ErrorActionPreference = $prev }
    @{ Code = $LASTEXITCODE; Out = ($out -join "`n") }
}

function Invoke-Psql {
    param([string]$Usuario, [string]$Db, [string]$Password, [string]$Sql)
    $env:PGPASSWORD = $Password
    try {
        Invoke-Nativo 'docker' ($composeArgs + @('exec', '-T', '-e', 'PGPASSWORD', 'postgres',
                'psql', '-h', '127.0.0.1', '-U', $Usuario, '-d', $Db, '-v', 'ON_ERROR_STOP=1', '-tAq', '-c', $Sql))
    }
    finally { Remove-Item Env:\PGPASSWORD -ErrorAction SilentlyContinue }
}

# ------------------------------------------------------------ 1. salud
Write-Host '== 1. Salud de contenedores'
$esperados = @('traefik', 'postgres', 'nats', 'otel-collector', 'lgtm')
$ps = Invoke-Nativo 'docker' ($composeArgs + @('--profile', '*', 'ps', '-a', '--format', '{{.Service}}|{{.State}}|{{.Health}}|{{.ExitCode}}'))
$estado = @{}
foreach ($l in ($ps.Out -split "`n")) {
    $p = $l.Trim() -split '\|'
    if ($p.Count -ge 4) { $estado[$p[0]] = @{ State = $p[1]; Health = $p[2]; Exit = $p[3] } }
}
foreach ($s in $esperados) {
    $e = $estado[$s]
    Write-Check "salud $s" ($null -ne $e -and $e.State -eq 'running' -and $e.Health -eq 'healthy') $(if ($e) { "($($e.State)/$($e.Health))" } else { '(no existe)' })
}

# ------------------------------------------------------------ 2. roles por servicio
Write-Host '== 2. Databases y roles (ADR-006)'
$servicios = @($envv.Keys | Where-Object { $_ -match '^SV_PG_(.+)_APP_PASSWORD$' } | ForEach-Object { ($_ -replace '^SV_PG_(.+)_APP_PASSWORD$', '$1').ToLower() } | Sort-Object)
foreach ($svc in $servicios) {
    $mayus = $svc.ToUpper()   # PowerShell no distingue mayúsculas en nombres de variables
    $app = "${svc}_app"; $owner = "${svc}_owner"; $relay = "${svc}_relay"
    $pwApp = $envv["SV_PG_${mayus}_APP_PASSWORD"]
    $pwOwner = $envv["SV_PG_${mayus}_OWNER_PASSWORD"]
    $pwRelay = $envv["SV_PG_${mayus}_RELAY_PASSWORD"]

    $r = Invoke-Psql $app $svc $pwApp 'select current_user'
    Write-Check "$app conecta a $svc" ($r.Code -eq 0 -and $r.Out.Trim() -eq $app)

    $r = Invoke-Psql $app $svc $pwApp 'create table smoke_ddl(id int)'
    Write-Check "$app sin DDL (CREATE TABLE rechazado)" ($r.Code -ne 0 -and $r.Out -match 'permission denied')

    $r = Invoke-Psql $app $svc $pwApp "select rolbypassrls::text || ',' || rolsuper::text || ',' || rolcreatedb::text || ',' || rolcreaterole::text from pg_roles where rolname = current_user"
    Write-Check "$app sin BYPASSRLS/SUPERUSER/CREATEDB/CREATEROLE" ($r.Code -eq 0 -and $r.Out.Trim() -eq 'false,false,false,false') "($($r.Out.Trim()))"

    $otra = if ($svc -eq 'ping') { 'ventas' } else { 'ping' }
    $r = Invoke-Psql $app $otra $pwApp 'select 1'
    Write-Check "$app no conecta a $otra (sin acceso cruzado)" ($r.Code -ne 0)

    $r = Invoke-Psql $relay $svc $pwRelay "select rolbypassrls::text from pg_roles where rolname = current_user"
    Write-Check "$relay conecta con BYPASSRLS" ($r.Code -eq 0 -and $r.Out.Trim() -eq 'true')

    $r = Invoke-Psql $relay $svc $pwRelay 'create table smoke_ddl(id int)'
    Write-Check "$relay sin DDL" ($r.Code -ne 0)

    $r = Invoke-Psql $owner $svc $pwOwner 'begin; create table smoke_ddl(id int); rollback;'
    Write-Check "$owner con DDL (en transacción revertida)" ($r.Code -eq 0)
}

# ------------------------------------------------------------ 3. streams
Write-Host '== 3. Streams NATS'
$esperadosStreams = @(Get-ChildItem (Join-Path $raiz 'nats/streams') -Filter *.json | ForEach-Object { $_.BaseName } | Sort-Object)
$env:NATS_PASSWORD = $envv['SV_NATS_ADMIN_PASSWORD']
try {
    $r = Invoke-Nativo 'docker' ($composeArgs + @('--profile', 'infra', '--profile', 'nats-init', 'run', '--rm', '--no-deps', '-T', '-e', 'NATS_PASSWORD',
            '--entrypoint', 'nats', 'nats-init', 'stream', 'ls', '--names'))
}
finally { Remove-Item Env:\NATS_PASSWORD -ErrorAction SilentlyContinue }
$actuales = @($r.Out -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '^[A-Z]+$' } | Sort-Object)
foreach ($s in $esperadosStreams) { Write-Check "stream $s" ($actuales -contains $s) }

# ------------------------------------------------------------ 4. puertos publicados
Write-Host '== 4. Puertos publicados al host'
$permitidos = @{}
$permitidos[[int]($envv['SV_HTTP_PORT'] | ForEach-Object { if ($_) { $_ } else { '80' } })] = '0.0.0.0'
$permitidos[[int]($envv['SV_HTTPS_PORT'] | ForEach-Object { if ($_) { $_ } else { '443' } })] = '0.0.0.0'
if ($publica) {
    foreach ($v in 'SV_PG_PORT', 'SV_NATS_PORT', 'SV_NATS_MON') { $permitidos[[int]$envv[$v]] = '127.0.0.1' }
}
$prohibidos = @(3306, 3307, 5432, 5433, 9001)
$r = Invoke-Nativo 'docker' @('ps', '--filter', "label=com.docker.compose.project=$($envv['COMPOSE_PROJECT_NAME'])", '--format', '{{.Names}}|{{.Ports}}')
$publicados = @()
foreach ($l in ($r.Out -split "`n")) {
    if (-not $l.Trim()) { continue }
    $nombre, $puertos = $l.Trim() -split '\|', 2
    foreach ($m in [regex]::Matches($puertos, '(\[::\]|[0-9.]+):(\d+)->')) {
        $publicados += [pscustomobject]@{ Contenedor = $nombre; Ip = $m.Groups[1].Value; Puerto = [int]$m.Groups[2].Value }
    }
}
foreach ($p in $publicados) {
    $ok = $permitidos.ContainsKey($p.Puerto) -and ($p.Puerto -notin $prohibidos)
    if ($ok -and $permitidos[$p.Puerto] -eq '127.0.0.1') { $ok = ($p.Ip -eq '127.0.0.1') }
    Write-Check "puerto $($p.Ip):$($p.Puerto) ($($p.Contenedor))" $ok $(if (-not $ok) { '(no permitido)' } else { '' })
}
Write-Check 'hay puertos publicados (Traefik)' ($publicados.Count -gt 0)

# ------------------------------------------------------------ 5. HTTPS con certificado de confianza
Write-Host '== 5. Grafana por HTTPS'
$dominio = if ($envv['SV_DOMINIO']) { $envv['SV_DOMINIO'] } else { 'sisventas.localhost' }
$curl = if ($IsLinux -or $IsMacOS) { 'curl' } else { 'curl.exe' }
$nulo = if ($IsLinux -or $IsMacOS) { '/dev/null' } else { 'NUL' }
# Schannel (Windows) exige comprobar revocación y la CA de mkcert no publica CRL: se omite solo eso; la cadena sí se verifica.
[string[]]$tlsExtra = if ($IsLinux -or $IsMacOS) { @() } else { @('--ssl-no-revoke') }
# Sin -k: falla si el certificado no es de confianza. curl resuelve *.localhost a 127.0.0.1.
$r = Invoke-Nativo $curl ($tlsExtra + @('-sS', '-o', $nulo, '-w', '%{http_code}|%{ssl_verify_result}', '--max-time', '10', "https://grafana.$dominio/api/health"))
Write-Check "https://grafana.$dominio (TLS verificado, 200)" ($r.Code -eq 0 -and $r.Out -match '^200\|0$') $(if ($r.Code -ne 0) { "($($r.Out))" } else { '' })
$r = Invoke-Nativo $curl @('-sS', '-o', $nulo, '-w', '%{http_code}|%{redirect_url}', '--max-time', '10', "http://grafana.$dominio/")
Write-Check 'http redirige a https' ($r.Out -match "^30[18]\|https://grafana\.$([regex]::Escape($dominio))/") "($($r.Out))"

Write-Host ''
if ($script:fallas -gt 0) { Write-Host "Humo: $($script:fallas) falla(s)" -ForegroundColor Red; exit 1 }
Write-Host 'Humo: todo OK' -ForegroundColor Green
exit 0
