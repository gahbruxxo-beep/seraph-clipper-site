# Instalador do Wattcha (instala so para o seu usuario, sem pedir administrador)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
$origem = $PSScriptRoot
$destino = Join-Path $env:LOCALAPPDATA 'Programs\Wattcha'
$versao = '1.0.0'
try { $m = [regex]::Match((Get-Content -Path (Join-Path $origem 'Wattcha.ps1') -Raw), "\`$VersaoApp = '([0-9.]+)'"); if ($m.Success) { $versao = $m.Groups[1].Value } } catch {}

function Get-WattchaQuitEventName([string]$File) {
    $full = [IO.Path]::GetFullPath($File).ToUpperInvariant()
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($full))).Replace('-', '') }
    finally { $sha.Dispose() }
    return 'Local\Wattcha-Quit-' + $digest
}

function Test-WattchaCommandLine([string]$CommandLine, [string]$InstallScript) {
    if (-not $CommandLine) { return $false }
    $pieces = [regex]::Matches($CommandLine, '(?:"(?:[^"\\]|\\.)*"|[^\s"]+)+')
    for ($i = 1; $i -lt $pieces.Count; $i++) {
        $flag = $pieces[$i].Value.ToLowerInvariant()
        # Match the real launcher grammar; never search inside a PowerShell command string.
        if ($flag -match '^[-/](c|co|com|comm|comma|comman|command|commandwithargs|e|ec|en|enc|encodedcommand)$') { return $false }
        if ($flag -match '^[-/](executionpolicy|ep|windowstyle|w|inputformat|inp|outputformat|out|workingdirectory|wd|settingsfile|configurationname)$') { $i++; continue }
        if ($flag -in @('-file','/file','-f','/f')) {
            if ($i + 1 -ge $pieces.Count) { return $false }
            $value = $pieces[$i+1].Value.Trim('"')
            if ($value -notmatch '^[A-Za-z]:\\') { return $false }
            try { return [IO.Path]::GetFullPath($value) -ieq [IO.Path]::GetFullPath($InstallScript) } catch { return $false }
        }
        if ($flag -notmatch '^[-/](nologo|noprofile|nop|noninteractive|noni|sta|mta|noprofileloadtime)$') { return $false }
    }
    return $false
}

function Close-InstalledWattcha([string]$File) {
    $find = {
        @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe' OR Name='pwsh.exe'" -ErrorAction Stop |
            Where-Object { $_.ProcessId -ne $PID -and (Test-WattchaCommandLine $_.CommandLine $File) })
    }
    $running = @(& $find)
    if (-not $running.Count) { return }
    $event = $null
    try {
        $event = [Threading.EventWaitHandle]::OpenExisting((Get-WattchaQuitEventName $File))
        [void]$event.Set()
    } catch { throw 'O Wattcha desta pasta esta aberto. Use Sair de vez na bandeja e tente novamente.' }
    finally { if ($event) { $event.Dispose() } }
    for ($i = 0; $i -lt 25; $i++) {
        if (@(& $find).Count -eq 0) { return }
        Start-Sleep -Milliseconds 200
    }
    throw 'O Wattcha desta pasta nao fechou a tempo. Nenhum processo foi forcado a sair.'
}
function Assert-WattchaPlainPath([string]$Path) {
    if (-not [IO.Path]::IsPathRooted($Path)) { throw 'caminho de instalacao relativo' }
    $p = [IO.Path]::GetFullPath($Path)
    while ($p) {
        if (Test-Path -LiteralPath $p -ErrorAction Stop) {
            $it = Get-Item -LiteralPath $p -Force -ErrorAction Stop
            if ($it.PSProvider.Name -ne 'FileSystem' -or ($it.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'caminho redirecionado' }
        }
        $p = [IO.Path]::GetDirectoryName($p)
    }
}

try {
    Assert-WattchaPlainPath $destino
    foreach ($a in @('Wattcha.ps1','Abrir-Wattcha.vbs','wattcha.ico','Desinstalar.ps1')) {
        $from = Join-Path $origem $a; $to = Join-Path $destino $a
        Assert-WattchaPlainPath $from
        Assert-WattchaPlainPath $to
        if (-not (Test-Path -LiteralPath $from -PathType Leaf)) { throw ('Arquivo ausente no pacote: ' + $a) }
    }
    Close-InstalledWattcha (Join-Path $destino 'Wattcha.ps1')
    New-Item -Path $destino -ItemType Directory -Force | Out-Null
    foreach ($a in @('Wattcha.ps1', 'Abrir-Wattcha.vbs', 'wattcha.ico', 'Desinstalar.ps1')) {
        Copy-Item -LiteralPath (Join-Path $origem $a) -Destination (Join-Path $destino $a) -Force
    }
    $vbs = Join-Path $destino 'Abrir-Wattcha.vbs'
    $ico = Join-Path $destino 'wattcha.ico'
    $ws = New-Object -ComObject WScript.Shell
    function NovoAtalho($caminho) {
        $l = $ws.CreateShortcut($caminho)
        $l.TargetPath = 'wscript.exe'
        $l.Arguments = '//B "' + $vbs + '"'
        $l.WorkingDirectory = $destino
        $l.IconLocation = $ico
        $l.Description = 'Wattcha - quanto o seu PC gasta de energia'
        $l.Save()
    }
    $menu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
    NovoAtalho (Join-Path $menu 'Wattcha.lnk')
    $r = [Windows.Forms.MessageBox]::Show('Criar um atalho do Wattcha na Area de Trabalho?', 'Instalando o Wattcha', 'YesNo', 'Question')
    if ($r -eq 'Yes') { NovoAtalho (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Wattcha.lnk') }
    # aparece em Configuracoes > Aplicativos (para desinstalar)
    $chave = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Wattcha'
    New-Item -Path $chave -Force | Out-Null
    Set-ItemProperty -Path $chave -Name DisplayName -Value 'Wattcha'
    Set-ItemProperty -Path $chave -Name DisplayVersion -Value $versao
    Set-ItemProperty -Path $chave -Name Publisher -Value 'Visus'
    Set-ItemProperty -Path $chave -Name DisplayIcon -Value $ico
    Set-ItemProperty -Path $chave -Name InstallLocation -Value $destino
    Set-ItemProperty -Path $chave -Name UninstallString -Value ('powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + (Join-Path $destino 'Desinstalar.ps1') + '"')
    Set-ItemProperty -Path $chave -Name NoModify -Value 1 -Type DWord
    Set-ItemProperty -Path $chave -Name NoRepair -Value 1 -Type DWord
    Start-Process -FilePath 'wscript.exe' -ArgumentList ('//B "' + $vbs + '"')
    [void][Windows.Forms.MessageBox]::Show('Wattcha instalado! Ele ja esta abrindo. Para abrir depois, use o atalho "Wattcha" no Menu Iniciar (ou na Area de Trabalho). Ele se atualiza sozinho.', 'Wattcha')
} catch {
    [void][Windows.Forms.MessageBox]::Show('Nao consegui instalar: ' + $_.Exception.Message, 'Wattcha')
    exit 1
}
