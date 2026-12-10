<#
.SYNOPSIS
  Prepara la PC para desarrollar sisventas-v2 (tarea 01-plataforma/T0, H-PLT-01).

.DESCRIPTION
  Verifica Docker (CPU/RAM asignadas), Git, Go, Node, Python/uv, JDK 21 (vía sv-env.ps1),
  Rust (rustup estable + VS Build Tools 2022 con C++), buf, mkcert, task (go-task), gitleaks y,
  opcionales, gh, psql y nats. Instala lo que falta con winget PREVIA CONFIRMACIÓN por
  cada herramienta. Verifica los puertos 80, 443 y los de .env. Muestra una tabla de estado.

  Idempotente: si todo está instalado no instala nada y termina con código 0.
  No cambia el JAVA_HOME global (usuario/máquina) ni el de la sesión actual.

  Código de salida: 0 = todo lo obligatorio está OK; 1 = falta algo obligatorio o hay un error.

.PARAMETER NoInstalar
  Solo verifica e informa; no pregunta ni instala nada.

.PARAMETER EnvFile
  Ruta del .env de plataforma (por defecto ..\.env). Si no existe, se usan los puertos por defecto.

.PARAMETER MinCpu
  CPU mínimas asignadas a Docker (por defecto 8).

.PARAMETER MinRamGB
  RAM mínima asignada a Docker en GB (por defecto 16).

.EXAMPLE
  .\scripts\setup-entorno.ps1
  .\scripts\setup-entorno.ps1 -NoInstalar
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$NoInstalar,
    [string]$EnvFile = '',
    [int]$MinCpu = 8,
    [int]$MinRamGB = 16
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $EnvFile) { $EnvFile = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) '..\.env' }

$script:Resultados = New-Object System.Collections.Generic.List[object]
$script:Instalaciones = 0
$script:PuertosProhibidos = @(3306, 3307, 5432, 5433, 9001)   # entorno-local.md §3

# ---------------------------------------------------------------- utilidades

function Add-Resultado {
    param([string]$Componente, [ValidateSet('OK', 'FALTA', 'ERROR', 'AVISO', 'INFO')][string]$Estado, [string]$Detalle, [bool]$Obligatorio = $true)
    $script:Resultados.Add([pscustomobject]@{
            Componente  = $Componente
            Estado      = $Estado
            Detalle     = $Detalle
            Obligatorio = $Obligatorio
        })
}

function Get-Ejecutable {
    param([string]$Nombre)
    # Ignora los alias de la Microsoft Store (python.exe en WindowsApps abre la tienda).
    Get-Command $Nombre -CommandType Application -ErrorAction SilentlyContinue |
        Where-Object { $Nombre -notin @('python', 'python3') -or $_.Source -notmatch '\\WindowsApps\\' } |
        Select-Object -First 1
}

function Invoke-Nativo {
    # Ejecuta un programa y devuelve stdout+stderr como líneas de texto (sin lanzar por stderr en PS 5.1).
    param([string]$Ruta, [string[]]$Argumentos)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $salida = & $Ruta @Argumentos 2>&1 | ForEach-Object { "$_" }
        return [pscustomobject]@{ Codigo = $LASTEXITCODE; Lineas = @($salida | Where-Object { $_ -and $_.Trim() }) }
    }
    catch {
        return [pscustomobject]@{ Codigo = -1; Lineas = @("$_") }
    }
    finally {
        $ErrorActionPreference = $prev
    }
}

function Get-Version {
    param([string]$Exe, [string[]]$Argumentos)
    $cmd = Get-Ejecutable $Exe
    if (-not $cmd) { return $null }
    $r = Invoke-Nativo $cmd.Source $Argumentos
    if ($r.Codigo -ne 0 -or $r.Lineas.Count -eq 0) { return $null }
    return $r.Lineas[0].Trim()
}

function Update-PathSesion {
    # Agrega a la sesión las entradas nuevas del PATH de máquina/usuario (tras instalar con winget).
    # Solo agrega: no reordena ni quita nada de la sesión actual.
    $actual = $env:PATH.Split(';') | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') }
    $registro = @(
        [Environment]::GetEnvironmentVariable('PATH', 'Machine'),
        [Environment]::GetEnvironmentVariable('PATH', 'User')
    ) -join ';'
    $nuevas = $registro.Split(';') | Where-Object { $_ } |
        ForEach-Object { [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\') } |
        Where-Object { $actual -notcontains $_ } | Select-Object -Unique
    if ($nuevas) { $env:PATH = ($env:PATH.TrimEnd(';') + ';' + ($nuevas -join ';')) }
}

function Confirm-Accion {
    param([string]$Que, [string]$Comando)
    if ($NoInstalar) { return $false }
    Write-Host ''
    Write-Host "Falta: $Que" -ForegroundColor Yellow
    Write-Host "  Comando: $Comando" -ForegroundColor DarkGray
    $r = Read-Host '  ¿Instalar ahora? [s/N]'
    return ($r -match '^\s*(s|si|sí|y|yes)\s*$')
}

function Install-ConWinget {
    param([string]$Id, [string]$Override)
    $argumentos = @('install', '--id', $Id, '--exact', '--source', 'winget',
        '--accept-package-agreements', '--accept-source-agreements')
    if ($Override) { $argumentos += @('--override', $Override) }
    & winget @argumentos
    $ok = ($LASTEXITCODE -eq 0)
    if ($ok) { $script:Instalaciones++ }
    Update-PathSesion
    return $ok
}

function Format-ComandoWinget {
    param([string]$Id, [string]$Override)
    $c = "winget install --id $Id --exact --source winget"
    if ($Override) { $c += " --override `"$Override`"" }
    return $c
}

# ---------------------------------------------------------------- herramientas simples (winget)

function Test-Herramienta {
    param([hashtable]$H)
    $obl = [bool]$H.Obligatoria
    $v = Get-Version $H.Exe $H.Args
    if ($v) { Add-Resultado $H.Nombre 'OK' $v $obl; return }

    $comando = Format-ComandoWinget $H.Winget
    $sufijo = if ($obl) { '' } else { ' (opcional)' }
    if (Confirm-Accion "$($H.Nombre)$sufijo" $comando) {
        if (Install-ConWinget $H.Winget) {
            $v = Get-Version $H.Exe $H.Args
            if ($v) { Add-Resultado $H.Nombre 'OK' "$v (instalado ahora)" $obl }
            else { Add-Resultado $H.Nombre 'AVISO' 'Instalado; abre una terminal nueva para que quede en PATH' $obl }
        }
        else { Add-Resultado $H.Nombre 'ERROR' "winget falló: $comando" $obl }
        return
    }
    $estado = if ($obl) { 'FALTA' } else { 'INFO' }
    Add-Resultado $H.Nombre $estado "No instalado. $comando" $obl
}

$herramientas = @(
    @{ Nombre = 'Git'; Exe = 'git'; Args = @('--version'); Winget = 'Git.Git'; Obligatoria = $true },
    @{ Nombre = 'Go'; Exe = 'go'; Args = @('version'); Winget = 'GoLang.Go'; Obligatoria = $true },
    @{ Nombre = 'Node.js'; Exe = 'node'; Args = @('--version'); Winget = 'OpenJS.NodeJS.LTS'; Obligatoria = $true },
    @{ Nombre = 'Python'; Exe = 'python'; Args = @('--version'); Winget = 'Python.Python.3.13'; Obligatoria = $true },
    @{ Nombre = 'uv'; Exe = 'uv'; Args = @('--version'); Winget = 'astral-sh.uv'; Obligatoria = $true },
    @{ Nombre = 'rustup'; Exe = 'rustup'; Args = @('--version'); Winget = 'Rustlang.Rustup'; Obligatoria = $true },
    @{ Nombre = 'buf'; Exe = 'buf'; Args = @('--version'); Winget = 'bufbuild.buf'; Obligatoria = $true },
    @{ Nombre = 'mkcert'; Exe = 'mkcert'; Args = @('-version'); Winget = 'FiloSottile.mkcert'; Obligatoria = $true },
    @{ Nombre = 'task (go-task)'; Exe = 'task'; Args = @('--version'); Winget = 'Task.Task'; Obligatoria = $true },
    @{ Nombre = 'gitleaks'; Exe = 'gitleaks'; Args = @('version'); Winget = 'Gitleaks.Gitleaks'; Obligatoria = $true },
    @{ Nombre = 'gh'; Exe = 'gh'; Args = @('--version'); Winget = 'GitHub.cli'; Obligatoria = $false },
    @{ Nombre = 'nats (CLI)'; Exe = 'nats'; Args = @('--version'); Winget = 'NATSAuthors.CLI'; Obligatoria = $false }
)

# ---------------------------------------------------------------- Docker

function Test-Docker {
    $docker = Get-Ejecutable 'docker'
    if (-not $docker) {
        $comando = Format-ComandoWinget 'Docker.DockerDesktop'
        if ((Confirm-Accion 'Docker Desktop' $comando) -and (Install-ConWinget 'Docker.DockerDesktop')) {
            Add-Resultado 'Docker' 'AVISO' 'Instalado ahora; inicia Docker Desktop y vuelve a ejecutar el script'
        }
        else { Add-Resultado 'Docker' 'FALTA' "No instalado. $comando" }
        return
    }
    $r = Invoke-Nativo $docker.Source @('info', '--format', '{{.ServerVersion}}|{{.NCPU}}|{{.MemTotal}}')
    if ($r.Codigo -ne 0 -or $r.Lineas.Count -eq 0 -or $r.Lineas[0] -notmatch '^([^|]+)\|(\d+)\|(\d+)$') {
        Add-Resultado 'Docker' 'ERROR' 'El daemon no responde: inicia Docker Desktop'
        return
    }
    $ver = $Matches[1]; $cpu = [int]$Matches[2]; $ramGB = [Math]::Round([double]$Matches[3] / 1GB, 1)
    $c = Invoke-Nativo $docker.Source @('compose', 'version', '--short')
    $compose = if ($c.Codigo -eq 0 -and $c.Lineas.Count) { $c.Lineas[0] } else { 'NO DISPONIBLE' }
    $detalle = "Engine $ver, Compose $compose, $cpu CPU, $ramGB GB asignados (mín. $MinCpu CPU / $MinRamGB GB)"
    if ($compose -eq 'NO DISPONIBLE') { Add-Resultado 'Docker' 'ERROR' $detalle; return }
    if ($cpu -lt $MinCpu -or $ramGB -lt $MinRamGB) {
        Add-Resultado 'Docker' 'ERROR' "$detalle. Sube los recursos en Docker Desktop > Settings > Resources (o .wslconfig)"
    }
    else { Add-Resultado 'Docker' 'OK' $detalle }
}

# ---------------------------------------------------------------- JDK 21 (sin tocar JAVA_HOME)

function Test-Jdk {
    $svEnv = Join-Path $PSScriptRoot 'sv-env.ps1'
    $ruta = & $svEnv -Version 21 -SoloRuta
    $global = [Environment]::GetEnvironmentVariable('JAVA_HOME', 'User')
    if (-not $global) { $global = [Environment]::GetEnvironmentVariable('JAVA_HOME', 'Machine') }
    if (-not $global) { $global = '(no definido)' }
    if (-not $ruta) {
        Add-Resultado 'JDK 21 (sv-env.ps1)' 'FALTA' 'No encontrado. Descarga Temurin 21 en ~/.jdks (IntelliJ) o define $env:SV_JDK_HOME. No se instala con winget para no alterar el PATH/JAVA_HOME global'
    }
    else {
        $r = Invoke-Nativo (Join-Path $ruta 'bin\java.exe') @('-version')
        $linea = if ($r.Lineas.Count) { $r.Lineas[0] } else { '?' }
        if ($r.Codigo -eq 0 -and $linea -match '"21[.\d]*"') {
            Add-Resultado 'JDK 21 (sv-env.ps1)' 'OK' "$linea en $ruta. Uso: . .\scripts\sv-env.ps1"
        }
        else { Add-Resultado 'JDK 21 (sv-env.ps1)' 'ERROR' "java -version inesperado: $linea" }
    }
    Add-Resultado 'JAVA_HOME global' 'INFO' "$global (sin cambios: lo usa el legado)" $false
}

# ---------------------------------------------------------------- Rust: toolchain estable + VS Build Tools C++

function Test-RustToolchain {
    $rustup = Get-Ejecutable 'rustup'
    if (-not $rustup) { return }   # ya informado como FALTA en la tabla de herramientas
    $r = Invoke-Nativo $rustup.Source @('toolchain', 'list')
    $tieneStable = ($r.Codigo -eq 0) -and (@($r.Lineas | Where-Object { $_ -match '^stable-' }).Count -gt 0)
    if (-not $tieneStable) {
        if (Confirm-Accion 'toolchain Rust estable' 'rustup toolchain install stable; rustup default stable') {
            $i = Invoke-Nativo $rustup.Source @('toolchain', 'install', 'stable')
            $d = Invoke-Nativo $rustup.Source @('default', 'stable')
            if ($i.Codigo -eq 0 -and $d.Codigo -eq 0) { $script:Instalaciones++ }
            else { Add-Resultado 'Rust (stable)' 'ERROR' ($i.Lineas + $d.Lineas | Select-Object -Last 1); return }
        }
        else { Add-Resultado 'Rust (stable)' 'FALTA' 'Sin toolchain estable: rustup toolchain install stable'; return }
    }
    $v = Get-Version 'cargo' @('--version')
    if (-not $v) {
        $cargo = Join-Path $HOME '.cargo\bin\cargo.exe'
        if (Test-Path -LiteralPath $cargo) { $v = (Invoke-Nativo $cargo @('--version')).Lineas | Select-Object -First 1 }
    }
    if ($v) { Add-Resultado 'Rust (stable)' 'OK' $v }
    else { Add-Resultado 'Rust (stable)' 'AVISO' 'cargo no está en PATH: abre una terminal nueva' }
}

function Test-VsBuildTools {
    $nombre = 'VS Build Tools C++'
    $componente = 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
    $workload = 'Microsoft.VisualStudio.Workload.VCTools'
    $override = "--wait --passive --add $workload --includeRecommended"
    $instalador = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer'
    $vswhere = Join-Path $instalador 'vswhere.exe'

    if (Test-Path -LiteralPath $vswhere) {
        # Cualquier VS 2022+ (Build Tools, Community, ...) con el compilador MSVC sirve para Rust.
        $con = Invoke-Nativo $vswhere @('-products', '*', '-version', '[17.0,', '-requires', $componente, '-latest', '-property', 'displayName')
        if ($con.Codigo -eq 0 -and $con.Lineas.Count) { Add-Resultado $nombre 'OK' $con.Lineas[0]; return }

        # Build Tools 2022 instalado pero sin la carga C++: se modifica la instalación existente.
        $bt = Invoke-Nativo $vswhere @('-products', 'Microsoft.VisualStudio.Product.BuildTools', '-version', '[17.0,18.0)', '-latest', '-property', 'installationPath')
        if ($bt.Codigo -eq 0 -and $bt.Lineas.Count) {
            $setup = Join-Path $instalador 'setup.exe'
            $argsVs = @('modify', '--installPath', $bt.Lineas[0], '--add', $workload, '--includeRecommended', '--passive', '--wait')
            if (Confirm-Accion "$nombre (agregar carga 'Desarrollo de escritorio con C++')" "`"$setup`" $($argsVs -join ' ')") {
                $p = Start-Process -FilePath $setup -ArgumentList $argsVs -Wait -PassThru -Verb RunAs
                if ($p.ExitCode -in 0, 3010) { $script:Instalaciones++; Add-Resultado $nombre 'OK' 'Carga C++ agregada (puede requerir reinicio)' }
                else { Add-Resultado $nombre 'ERROR' "El instalador de VS terminó con código $($p.ExitCode)" }
            }
            else { Add-Resultado $nombre 'FALTA' "Build Tools 2022 sin la carga C++ ($workload)" }
            return
        }
    }

    $comando = Format-ComandoWinget 'Microsoft.VisualStudio.2022.BuildTools' $override
    if (Confirm-Accion "$nombre (Build Tools 2022 + 'Desarrollo de escritorio con C++', varios GB, pide UAC)" $comando) {
        if (Install-ConWinget 'Microsoft.VisualStudio.2022.BuildTools' $override) {
            Add-Resultado $nombre 'OK' 'Instalado ahora (puede requerir reinicio)'
        }
        else { Add-Resultado $nombre 'ERROR' "winget falló: $comando" }
        return
    }
    Add-Resultado $nombre 'FALTA' "No instalado. $comando"
}

# ---------------------------------------------------------------- psql y Jaspersoft (solo informan)

function Test-Psql {
    $v = Get-Version 'psql' @('--version')
    if ($v) { Add-Resultado 'psql' 'OK' $v $false }
    else { Add-Resultado 'psql' 'INFO' 'No instalado (opcional). PostgreSQL corre en Docker: task db:psql SVC=<servicio>' $false }
}

function Test-Jaspersoft {
    $raices = @(
        (Join-Path $env:ProgramFiles 'Jaspersoft'),
        (Join-Path $env:ProgramFiles 'TIBCO'),
        (Join-Path ${env:ProgramFiles(x86)} 'Jaspersoft'),
        (Join-Path $env:LOCALAPPDATA 'Programs')
    )
    $dirs = foreach ($r in $raices) {
        if (Test-Path -LiteralPath $r) {
            Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match '^Jaspersoft Studio' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'Jaspersoft Studio.exe')) }
        }
    }
    $nombres = @($dirs | ForEach-Object { $_.Name -replace '^Jaspersoft Studio-?', '' } | Sort-Object -Unique)
    $v7 = @($nombres | Where-Object { $_ -match '^7\.' })
    if ($v7.Count) { Add-Resultado 'Jaspersoft Studio 7' 'OK' ($v7 -join ', ') $false }
    else {
        $otras = if ($nombres.Count) { " Encontradas: $($nombres -join ', ')." } else { '' }
        Add-Resultado 'Jaspersoft Studio 7' 'INFO' "No instalado (manual, se necesita antes de 12-reportes).$otras" $false
    }
}

# ---------------------------------------------------------------- Puertos

function Read-DotEnv {
    param([string]$Ruta)
    $valores = @{}
    if (Test-Path -LiteralPath $Ruta) {
        foreach ($l in Get-Content -LiteralPath $Ruta) {
            if ($l -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') { $valores[$Matches[1]] = $Matches[2].Trim('"', "'") }
        }
    }
    return $valores
}

function Get-OcupantePuerto {
    param([int]$Puerto)
    $con = Get-NetTCPConnection -State Listen -LocalPort $Puerto -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $con) { return $null }
    $proc = Get-Process -Id $con.OwningProcess -ErrorAction SilentlyContinue
    $nombre = if ($proc) { "$($proc.ProcessName) (PID $($con.OwningProcess))" } else { "PID $($con.OwningProcess)" }
    if ($proc -and $proc.ProcessName -match '^(com\.docker\.backend|wslrelay|vpnkit|docker-proxy)') {
        $docker = Get-Ejecutable 'docker'
        if ($docker) {
            $r = Invoke-Nativo $docker.Source @('ps', '--filter', "publish=$Puerto", '--format', '{{.Names}}')
            if ($r.Codigo -eq 0 -and $r.Lineas.Count) { $nombre += ", contenedor $($r.Lineas -join ', ')" }
        }
    }
    return $nombre
}

# Rangos TCP que Windows/Hyper-V reserva (dinámicos: pueden cambiar tras reiniciar). Docker no
# puede publicar un puerto dentro de ellos (P-PLT-13). Salida de netsh: líneas "inicio  fin [*]".
function Get-RangosExcluidos {
    $r = Invoke-Nativo 'netsh' @('int', 'ipv4', 'show', 'excludedportrange', 'protocol=tcp')
    $rangos = @()
    if ($r.Codigo -ne 0) { return $rangos }
    foreach ($l in $r.Lineas) {
        if ($l -match '^\s*(\d+)\s+(\d+)') { $rangos += , @([int]$Matches[1], [int]$Matches[2]) }
    }
    return $rangos
}

function Test-Puertos {
    $rangosExcluidos = Get-RangosExcluidos
    $envPresente = Test-Path -LiteralPath $EnvFile
    $vals = Read-DotEnv $EnvFile
    $origen = if ($envPresente) { '.env' } else { 'por defecto (.env aún no existe)' }
    $puertos = @(
        @{ Var = $null; Defecto = 80; Uso = 'Traefik HTTP' },
        @{ Var = $null; Defecto = 443; Uso = 'Traefik HTTPS' },
        @{ Var = 'SV_PG_PORT'; Defecto = 56432; Uso = 'PostgreSQL (opcional)' },
        @{ Var = 'SV_NATS_PORT'; Defecto = 54222; Uso = 'NATS (opcional)' },
        @{ Var = 'SV_NATS_MON'; Defecto = 58222; Uso = 'NATS monitor (opcional)' }
    )
    foreach ($p in $puertos) {
        $puerto = $p.Defecto
        if ($p.Var -and $vals.ContainsKey($p.Var) -and $vals[$p.Var] -match '^\d+$') { $puerto = [int]$vals[$p.Var] }
        $etiqueta = "Puerto $puerto ($($p.Uso))"
        $cambio = if ($p.Var) { "cámbialo con $($p.Var) en .env" } else { 'sin variable: Traefik usa 80/443; libera el puerto' }

        if ($puerto -in $script:PuertosProhibidos) {
            Add-Resultado $etiqueta 'ERROR' "Puerto reservado por otros proyectos ($($script:PuertosProhibidos -join ', ')); $cambio"
            continue
        }
        $rango = $rangosExcluidos | Where-Object { $puerto -ge $_[0] -and $puerto -le $_[1] } | Select-Object -First 1
        if ($rango) {
            Add-Resultado $etiqueta 'ERROR' "Windows/Hyper-V reserva el rango $($rango[0])-$($rango[1]) (netsh int ipv4 show excludedportrange protocol=tcp): Docker no puede publicarlo; $cambio"
            continue
        }
        $ocupante = Get-OcupantePuerto $puerto
        if ($ocupante) { Add-Resultado $etiqueta 'AVISO' "Ocupado por $ocupante; $cambio" }
        else {
            $fuente = if ($p.Var) { " [$($p.Var), $origen]" } else { '' }
            Add-Resultado $etiqueta 'OK' "Libre$fuente"
        }
    }
}

# ---------------------------------------------------------------- ejecución

Write-Host 'sisventas-v2 · preparación de la PC (01-plataforma/T0)' -ForegroundColor Cyan
if ($NoInstalar) { Write-Host 'Modo -NoInstalar: solo verificación.' -ForegroundColor DarkGray }

if (-not $NoInstalar -and -not (Get-Ejecutable 'winget')) {
    Write-Warning 'winget no está disponible: solo se verificará (instálalo desde "App Installer" de Microsoft Store).'
    $NoInstalar = $true
}

Test-Docker
foreach ($h in $herramientas) { Test-Herramienta $h }
Test-RustToolchain
Test-VsBuildTools
Test-Jdk
Test-Psql
Test-Jaspersoft
Test-Puertos

# ---------------------------------------------------------------- tabla de estado

$colores = @{ OK = 'Green'; FALTA = 'Red'; ERROR = 'Red'; AVISO = 'Yellow'; INFO = 'Gray' }
$anchoC = [Math]::Max(10, ($script:Resultados | ForEach-Object { $_.Componente.Length } | Measure-Object -Maximum).Maximum)
Write-Host ''
Write-Host ('{0}  {1,-6}  {2}' -f 'Componente'.PadRight($anchoC), 'Estado', 'Detalle')
Write-Host ('{0}  {1}  {2}' -f ('-' * $anchoC), ('-' * 6), ('-' * 40))
foreach ($r in $script:Resultados) {
    Write-Host ('{0}  {1,-6}  {2}' -f $r.Componente.PadRight($anchoC), $r.Estado, $r.Detalle) -ForegroundColor $colores[$r.Estado]
}

$pendientes = @($script:Resultados | Where-Object { $_.Obligatorio -and $_.Estado -in 'FALTA', 'ERROR' })
Write-Host ''
Write-Host "Instalaciones en esta ejecución: $($script:Instalaciones)"
if ($pendientes.Count) {
    Write-Host "Pendientes obligatorios: $($pendientes.Count) ($(($pendientes | ForEach-Object Componente) -join ', '))" -ForegroundColor Red
    exit 1
}
Write-Host 'Entorno listo.' -ForegroundColor Green
exit 0
