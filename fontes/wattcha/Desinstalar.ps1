
# Desinstalador Wattcha: caminho exato, encerramento cooperativo e comprovacao.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
$destino = Join-Path $env:LOCALAPPDATA 'Programs\Wattcha'
$dados = Join-Path $env:LOCALAPPDATA 'Wattcha'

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

function Remove-WattchaTree([string]$Path) {
    $resolved = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).ProviderPath
    if ($resolved -ine [IO.Path]::GetFullPath($Path)) { throw 'caminho de dados inesperado' }
    Assert-WattchaPlainPath $resolved
    $pending = New-Object 'Collections.Generic.Stack[string]'
    $pending.Push($resolved)
    $dirList = New-Object 'Collections.Generic.List[string]'
    $fileList = New-Object 'Collections.Generic.List[string]'
    while ($pending.Count) {
        $dir = $pending.Pop()
        Assert-WattchaPlainPath $dir
        $dirList.Add($dir)
        foreach ($item in (Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)) {
            Assert-WattchaPlainPath $item.FullName
            if (-not $item.FullName.StartsWith($resolved.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { throw 'arquivo fora da pasta de dados' }
            if ($item.PSIsContainer) { $pending.Push($item.FullName) } else { $fileList.Add($item.FullName) }
        }
    }
    foreach ($file in $fileList) { Assert-WattchaPlainPath $file; Remove-Item -LiteralPath $file -Force -ErrorAction Stop }
    for ($i = $dirList.Count - 1; $i -ge 0; $i--) {
        $dir = $dirList[$i]
        Assert-WattchaPlainPath $dir
        if (@(Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop).Count -gt 0) { throw 'Pasta mudou durante a remocao; arquivo adicional preservado.' }
        [IO.Directory]::Delete($dir, $false)
    }
}
function Remove-WattchaShortcut($Path, $ExpectedVbs) {
    if (-not (Test-Path -LiteralPath $Path)) { return }
    Assert-WattchaPlainPath $Path
    $link = (New-Object -ComObject WScript.Shell).CreateShortcut($Path)
    if ([IO.Path]::GetFileName($link.TargetPath) -ine 'wscript.exe' -or $link.Arguments -ine ('//B "' + $ExpectedVbs + '"')) {
        throw 'Atalho inesperado; o arquivo foi preservado.'
    }
    Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (Test-Path -LiteralPath $Path) { throw 'Atalho continua presente.' }
}
$r = [Windows.Forms.MessageBox]::Show('Remover o Wattcha deste computador?', 'Desinstalar o Wattcha', 'YesNo', 'Question')
if ($r -ne 'Yes') { exit }
try {
    Assert-WattchaPlainPath $destino
    Assert-WattchaPlainPath $dados
    if ([IO.Path]::GetFullPath($PSScriptRoot) -ine [IO.Path]::GetFullPath($destino)) { throw 'Use o desinstalador da copia instalada.' }
    Close-InstalledWattcha (Join-Path $destino 'Wattcha.ps1')
    $expected = @('Abrir-Wattcha.vbs','Wattcha.ps1','Wattcha.ps1.bak','wattcha.ico','Desinstalar.ps1','erro-wattcha.txt')
    $unknown = @(Get-ChildItem -LiteralPath $destino -Force | Where-Object { $_.PSIsContainer -or $_.Name -notin $expected })
    if ($unknown.Count) { throw 'A pasta contem itens desconhecidos; eles foram preservados. Confira a pasta do programa antes de repetir.' }
    foreach ($name in $expected) { Assert-WattchaPlainPath (Join-Path $destino $name) }
    $tasks = @('Wattcha-Iniciar','Wattcha-Hibernar','Wattcha-Acordar')
    $current = @(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop)
    foreach ($name in $tasks) {
        $task = @($current | Where-Object TaskName -eq $name)
        if ($task.Count) { Unregister-ScheduledTask -TaskName $name -TaskPath '\' -Confirm:$false -ErrorAction Stop }
    }
    if (@(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object TaskName -in $tasks).Count) { throw 'Tarefa do Wattcha continua registrada.' }
    $run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    if (Test-Path -LiteralPath $run) {
        $value = (Get-Item -LiteralPath $run -ErrorAction Stop).GetValue('Wattcha')
        if ($null -ne $value) { Remove-ItemProperty -LiteralPath $run -Name 'Wattcha' -ErrorAction Stop }
        if ($null -ne (Get-Item -LiteralPath $run -ErrorAction Stop).GetValue('Wattcha')) { throw 'Inicializacao continua registrada.' }
    }
    $vbs = Join-Path $destino 'Abrir-Wattcha.vbs'
    Remove-WattchaShortcut (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Wattcha.lnk') $vbs
    Remove-WattchaShortcut (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Wattcha.lnk') $vbs
    $r2 = [Windows.Forms.MessageBox]::Show('Apagar tambem o historico e os ajustes? Se escolher Nao, eles ficam guardados.', 'Desinstalar o Wattcha', 'YesNo', 'Question')
    if ($r2 -eq 'Yes' -and (Test-Path -LiteralPath $dados)) { Remove-WattchaTree $dados }
    foreach ($name in $expected) {
        $file = Join-Path $destino $name
        if (Test-Path -LiteralPath $file) { Assert-WattchaPlainPath $file; Remove-Item -LiteralPath $file -Force -ErrorAction Stop }
    }
    [IO.Directory]::Delete($destino, $false)
    if ((Test-Path -LiteralPath $destino) -or ($r2 -eq 'Yes' -and (Test-Path -LiteralPath $dados))) { throw 'A remocao nao foi confirmada.' }
    $chave = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\Wattcha'
    if (Test-Path -LiteralPath $chave) { Remove-Item -LiteralPath $chave -Force -ErrorAction Stop }
    if (Test-Path -LiteralPath $chave) { throw 'A entrada de desinstalacao permanece.' }
    [void][Windows.Forms.MessageBox]::Show('Wattcha removido. Historico ' + $(if ($r2 -eq 'Yes') {'removido.'} else {'preservado.'}), 'Wattcha')
} catch {
    [void][Windows.Forms.MessageBox]::Show('Nao confirmei a remocao completa: ' + $_.Exception.Message, 'Wattcha')
    exit 1
}
