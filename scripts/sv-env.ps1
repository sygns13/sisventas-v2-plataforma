<#
.SYNOPSIS
  Fija JDK 21 (o la versión indicada) SOLO en la sesión actual de PowerShell.

.DESCRIPTION
  Solo modifica $env:JAVA_HOME y $env:PATH del proceso actual. Nunca toca las variables
  de usuario ni de máquina: el JAVA_HOME global (JDK 8 del legado) no cambia.
  Es idempotente: ejecutarlo varias veces no duplica entradas en PATH.

  Busca el JDK en este orden:
    1. $env:SV_JDK_HOME (si apunta a un JDK de la versión pedida)
    2. ~/.jdks/*            (JDKs descargados por IntelliJ)
    3. C:\Program Files\{Eclipse Adoptium,Java,Microsoft,Zulu}\*
  y elige la versión más alta de la serie pedida (según el archivo 'release').

.PARAMETER Version
  Versión mayor de Java. Por defecto 21.

.PARAMETER SoloRuta
  No cambia nada: solo devuelve la ruta del JDK encontrado ($null si no hay).

.EXAMPLE
  . .\scripts\sv-env.ps1          # fija JDK 21 en esta sesión
  .\scripts\sv-env.ps1 -SoloRuta  # muestra la ruta, sin cambios
#>
[CmdletBinding()]
param(
    [int]$Version = 21,
    [switch]$SoloRuta
)

$svJdkBuscar = {
    param([int]$Mayor)

    $candidatos = New-Object System.Collections.Generic.List[string]
    if ($env:SV_JDK_HOME) { $candidatos.Add($env:SV_JDK_HOME) }

    $raices = @(
        (Join-Path $HOME '.jdks'),
        (Join-Path $env:ProgramFiles 'Eclipse Adoptium'),
        (Join-Path $env:ProgramFiles 'Java'),
        (Join-Path $env:ProgramFiles 'Microsoft'),
        (Join-Path $env:ProgramFiles 'Zulu')
    )
    foreach ($raiz in $raices) {
        if (Test-Path -LiteralPath $raiz) {
            Get-ChildItem -LiteralPath $raiz -Directory -ErrorAction SilentlyContinue |
                ForEach-Object { $candidatos.Add($_.FullName) }
        }
    }

    $encontrados = foreach ($dir in $candidatos) {
        $release = Join-Path $dir 'release'
        $java = Join-Path $dir 'bin\java.exe'
        if (-not ((Test-Path -LiteralPath $release) -and (Test-Path -LiteralPath $java))) { continue }
        $linea = Select-String -LiteralPath $release -Pattern '^JAVA_VERSION="([^"]+)"' | Select-Object -First 1
        if (-not $linea) { continue }
        $texto = $linea.Matches[0].Groups[1].Value          # p. ej. 21.0.13
        $partes = ($texto -replace '[^0-9.]', '.').Split('.') | Where-Object { $_ -ne '' }
        if ([int]$partes[0] -ne $Mayor) { continue }
        $num = @(0, 0, 0, 0)
        for ($i = 0; $i -lt [Math]::Min(4, $partes.Count); $i++) { $num[$i] = [int]$partes[$i] }
        [pscustomobject]@{
            Ruta    = $dir
            Version = $texto
            Orden   = New-Object System.Version($num[0], $num[1], $num[2], $num[3])
            Forzado = ($dir -eq $env:SV_JDK_HOME)
        }
    }

    $encontrados |
        Sort-Object -Property @{ Expression = 'Forzado'; Descending = $true }, @{ Expression = 'Orden'; Descending = $true } |
        Select-Object -First 1
}

$svJdk = & $svJdkBuscar $Version

if ($SoloRuta) {
    if ($svJdk) { return $svJdk.Ruta } else { return $null }
}

if (-not $svJdk) {
    Write-Warning "No se encontró un JDK $Version. Descárgalo en ~/.jdks (IntelliJ: File > Project Structure > SDKs > Download JDK, Temurin $Version) o define `$env:SV_JDK_HOME."
    return
}

# Solo ámbito de proceso (la sesión actual). Nunca [Environment]::SetEnvironmentVariable(..., 'User'|'Machine').
$svBin = Join-Path $svJdk.Ruta 'bin'
$env:JAVA_HOME = $svJdk.Ruta
$svResto = $env:PATH.Split(';') | Where-Object { $_ -and ($_.TrimEnd('\') -ne $svBin.TrimEnd('\')) }
$env:PATH = (@($svBin) + $svResto) -join ';'

Write-Host "JDK $($svJdk.Version) activo solo en esta sesión: $($svJdk.Ruta)" -ForegroundColor Green
Remove-Variable svJdkBuscar, svJdk, svBin, svResto -ErrorAction SilentlyContinue
