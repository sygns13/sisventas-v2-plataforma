<#
.SYNOPSIS
  Genera .env a partir de .env.example con contraseñas aleatorias (H-PLT-03).
.DESCRIPTION
  Si .env ya existe, agrega solo las variables nuevas de .env.example (no cambia las existentes).
  Cada valor __GENERAR__ se reemplaza por 32 caracteres alfanuméricos aleatorios (RNG criptográfico).
  Compatible con Windows PowerShell 5.1 y pwsh 7 (Linux/CI).
#>
[CmdletBinding()]
param(
    [string]$Ejemplo,
    [string]$Destino
)
$ErrorActionPreference = 'Stop'
$raiz = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if (-not $Ejemplo) { $Ejemplo = Join-Path $raiz '.env.example' }
if (-not $Destino) { $Destino = Join-Path $raiz '.env' }

$alfabeto = [char[]]'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
function New-Secreto {
    param([int]$Largo = 32)
    $bytes = New-Object byte[] ($Largo * 2)
    $sb = New-Object System.Text.StringBuilder
    while ($sb.Length -lt $Largo) {
        $rng.GetBytes($bytes)
        foreach ($b in $bytes) {
            # Descarta valores >= 248 para evitar sesgo de módulo (248 = 4 * 62)
            if ($b -lt 248 -and $sb.Length -lt $Largo) { [void]$sb.Append($alfabeto[$b % 62]) }
        }
    }
    $sb.ToString()
}

$existentes = @{}
if (Test-Path $Destino) {
    foreach ($l in Get-Content $Destino) {
        if ($l -match '^\s*([A-Za-z_][A-Za-z0-9_]*)=') { $existentes[$Matches[1]] = $true }
    }
}

$nuevas = New-Object System.Collections.Generic.List[string]
foreach ($l in Get-Content $Ejemplo) {
    if ($l -match '^\s*([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
        if ($existentes.ContainsKey($Matches[1])) { continue }
        $valor = $Matches[2]
        if ($valor -eq '__GENERAR__') { $valor = New-Secreto }
        $nuevas.Add("$($Matches[1])=$valor")
    }
    elseif (-not (Test-Path $Destino)) {
        $nuevas.Add($l)   # comentarios y líneas vacías solo al crear
    }
}

$utf8SinBom = New-Object System.Text.UTF8Encoding($false)
if (-not (Test-Path $Destino)) {
    [System.IO.File]::WriteAllText($Destino, (($nuevas -join "`n") + "`n"), $utf8SinBom)
    Write-Host ".env creado con contraseñas aleatorias: $Destino"
}
elseif ($nuevas.Count -gt 0) {
    $texto = [System.IO.File]::ReadAllText($Destino)
    if ($texto.Length -gt 0 -and -not $texto.EndsWith("`n")) { $texto += "`n" }
    $texto += "# Agregadas por generar-env.ps1`n" + (($nuevas -join "`n") + "`n")
    [System.IO.File]::WriteAllText($Destino, $texto, $utf8SinBom)
    Write-Host ".env existente: se agregaron $($nuevas.Count) variable(s) nuevas"
}
else {
    Write-Host '.env al día (sin cambios)'
}
