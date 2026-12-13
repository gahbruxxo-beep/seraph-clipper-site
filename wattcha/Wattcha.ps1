# ============================================================
#  WATTCHA  -  energia + desempenho do PC  (programa com janela)
#  Aba 1: mede o PC todo em tempo real (kWh e R$).  E uma ESTIMATIVA.
#  Aba 2: modos de desempenho (Equilibrado / Alto desempenho / Gaming).
#  Aba 3: limpeza de lixo (moderada ou agressiva).
#  Aba 4: hibernacao (ligar, agendar horario ou desligar).
#  Aba 5: ajustes (abrir com o Windows, ficar perto do relogio).
#  O medidor tem 2 telas: AO VIVO e HISTORICO (por dia).
# ============================================================
param([switch]$Segundo, [switch]$AguardarFechar, [switch]$Medir)
$ErrorActionPreference = 'SilentlyContinue'
$VersaoApp = '1.0.5'
$UrlsBase = @('https://visusclipper.online/wattcha/', 'https://gahbruxxo-beep.github.io/seraph-clipper-site/wattcha/')
# Chave PUBLICA que confere as atualizacoes. So quem tem a chave privada (guardada fora do site) consegue assinar.
# O campo "assinatura" do versao.json e RSA-SHA256 (PKCS#1 v1.5) feito sobre os bytes do proprio Wattcha.ps1 novo, em base64.
$ChavePublicaAtu = '<RSAKeyValue><Modulus>vNBvEKnpWA6LL8cpVKJVDsHzcGEXhfVEwAFE2wLLS2blbXt6YHYHY/dk3k67+q4Gas3Ce+SxScSDe3ymRkMOeQ3t/OeQGEOC2wcRq9lCgA/PjYpKqm+ewQ9+Gvd08o78fDRFVPvmhy0Lik2WCWcqZX4jdrl744xqFSedvzrK0i+rWg9Am9wakrGkFwF2R+PEQozSaIgwVyU6usE1kOFA4eri0TCfDOEijTOshCBgq3Ojkx7RqdMCmDZNGuQ6etzfzK+Y3cXWnT0s3eHjto3MqPXALHLwABtXaXpX3UR7tk3Cs1Ltgaa+WKJop1sGbIydOQbe4/L3M6Bn36g1qcqApCa6+RJPMXb6QBAgeq24XdKjY+0Sx4DVdSwyMzf1t5EzrmZ4g3h2amxmi+MbgAXE414yFEdf6xVmQMDq983UP09ksvpAF71sDaSqUE2ssUnVaZRr2vl6iOM0xM/yadzSg3C0VYNs5SWYiaM3kTM9UIcRyMc1c2cbn3Fl0KtkI49t</Modulus><Exponent>AQAB</Exponent></RSAKeyValue>'
$SegundosPorEndereco = 30   # tempo maximo esperando cada endereco antes de tentar o proximo
$script:idxBase = 0
$script:baseOk = $null
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()
$inv = [Globalization.CultureInfo]::InvariantCulture

# ---- Padroes (conta de luz: R$ 202 / 186 kWh = R$ 1,086 por kWh) ----
$TarifaPadrao = '1,086'
$HorasPadrao  = '24'

# ---- so uma copia do programa por vez ----
$script:mutex = $null; $evAbrir = $null
$temOutra = $false
try {
    $script:mutex = New-Object Threading.Mutex($false, 'Local\Wattcha')
    $espera = 0; if ($AguardarFechar) { $espera = 15000 }
    $ok = $false
    try { $ok = $script:mutex.WaitOne($espera) } catch [Threading.AbandonedMutexException] { $ok = $true }
    if (-not $ok) { $temOutra = $true }
} catch { $temOutra = $true }
try { $evAbrir = New-Object Threading.EventWaitHandle($false, [Threading.EventResetMode]::AutoReset, 'Local\Wattcha-Abrir') } catch {}
if ($temOutra) {
    $enviado = $false
    try { if ($evAbrir) { [void]$evAbrir.Set(); $enviado = $true } } catch {}
    if (-not $enviado) { [void][Windows.Forms.MessageBox]::Show('O programa ja esta aberto: clique no icone perto do relogio.', 'Wattcha') }
    exit
}


# Install only a fully verified file, using a same-directory namespace swap.
# Never fall back to truncating the active file if the filesystem cannot replace it.
function Write-WattchaAtomicBytes {
    param([string]$Path, [byte[]]$Bytes, [scriptblock]$Validate = { param($b) }, [switch]$KeepBackup,
          [scriptblock]$ReplaceFile = { param($stage, $target, $backup) [IO.File]::Replace($stage, $target, $backup, $false) })
    $target = [IO.Path]::GetFullPath($Path)
    $parent = [IO.Path]::GetDirectoryName($target)
    $stage = [IO.Path]::Combine($parent, '.wattcha-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $backup = if ($KeepBackup) { $target + '.bak' } else { $stage + '.old' }
    foreach ($check in @($target, $backup)) {
        if ($check -and (Test-Path -LiteralPath $check)) {
            $old = Get-Item -LiteralPath $check -Force -ErrorAction Stop
            if ($old.PSIsContainer -or ($old.Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'destino inseguro' }
        }
    }
    try {
        $f = [IO.FileStream]::new($stage, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try { $f.Write($Bytes, 0, $Bytes.Length); $f.Flush($true) } finally { $f.Dispose() }
        $verify = [IO.File]::ReadAllBytes($stage)
        & $Validate $verify | Out-Null
        if ([IO.File]::Exists($target)) { & $ReplaceFile $stage $target $backup | Out-Null }
        else { [IO.File]::Move($stage, $target) }
    } finally {
        if ([IO.File]::Exists($stage)) { try { [IO.File]::Delete($stage) } catch {} }
        if (-not $KeepBackup -and [IO.File]::Exists($backup)) { try { [IO.File]::Delete($backup) } catch {} }
    }
}
function Write-WattchaAtomicText($Path, [string]$Text, [switch]$PreserveBackup) {
    $encoding = [Text.UTF8Encoding]::new($true)
    [byte[]]$bytes = $encoding.GetPreamble() + $encoding.GetBytes($Text)
    Write-WattchaAtomicBytes -Path $Path -Bytes $bytes -KeepBackup:(-not $PreserveBackup)
}
function AvisarFalhaDados($Message) {
    if ($script:lDadosAviso) { $script:lDadosAviso.Text = $Message }
    $script:avisoDados = $Message
}


function Get-WattchaQuitEventName([string]$File) {
    $full = [IO.Path]::GetFullPath($File).ToUpperInvariant()
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $digest = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($full))).Replace('-', '') }
    finally { $sha.Dispose() }
    return 'Local\Wattcha-Quit-' + $digest
}

$evQuit = $null
try { $evQuit = [Threading.EventWaitHandle]::new($false, [Threading.EventResetMode]::AutoReset, (Get-WattchaQuitEventName $PSCommandPath)) } catch {}

# ---- configuracao e historico guardados em %LOCALAPPDATA%\Wattcha ----
$pastaDados = Join-Path $env:LOCALAPPDATA 'Wattcha'
$pastaAntiga = Join-Path $env:LOCALAPPDATA 'MedidorEnergia'
if (-not (Test-Path $pastaDados) -and (Test-Path $pastaAntiga)) { try { Copy-Item -Path $pastaAntiga -Destination $pastaDados -Recurse -Force } catch {} }
if (-not (Test-Path $pastaDados)) { New-Item -Path $pastaDados -ItemType Directory -Force | Out-Null }
$arqCfg = Join-Path $pastaDados 'config.json'
$arqHist = Join-Path $pastaDados 'historico.csv'
$script:cfgInvalid = $false
$cfg = [pscustomobject]@{ Tarifa = $TarifaPadrao; Horas = $HorasPadrao; Monitor = '0'; Bandeja = $true; AutoAtualizar = $true; UltimaChecagem = ''; Calibracao = '100' }

foreach ($cfgPath in @($arqCfg, ($arqCfg + '.bak'))) {
    if (-not (Test-Path -LiteralPath $cfgPath)) { continue }
    try {
        $j = Get-Content -LiteralPath $cfgPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        if (-not $j -or $j -is [array] -or $null -eq $j.PSObject.Properties['Tarifa']) { throw 'configuracao invalida' }
        foreach ($k in @('Tarifa', 'Horas', 'Monitor', 'Bandeja', 'AutoAtualizar', 'UltimaChecagem', 'Calibracao')) { if ($j.$k -ne $null) { $cfg.$k = $j.$k } }
        break
    } catch { $script:cfgInvalid = $true; $script:avisoDados = 'Ajustes invalidos; tentando a copia anterior.' }
}


function SalvarCfg {
    try {
        $script:cfg.Tarifa = '' + $script:tTarifa.Text
        $script:cfg.Horas = '' + $script:tHoras.Text
        $script:cfg.Monitor = '' + $script:tMonitor.Text
        $script:cfg.Calibracao = '' + $script:tCalibracao.Text
        Write-WattchaAtomicText $script:arqCfg ($script:cfg | ConvertTo-Json) -PreserveBackup:$script:cfgInvalid
        $script:cfgInvalid = $false
    } catch { AvisarFalhaDados 'Nao consegui salvar os ajustes; nenhum arquivo valido foi apagado.' }
}

# ---------------- Descobre o hardware ----------------
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$cpuNome = ('' + $cpu.Name).Trim()
$nucleos = [int]$cpu.NumberOfCores
if ($nucleos -lt 1) { $nucleos = 4 }
$notebook = [bool](Get-CimInstance Win32_Battery)

$tdp = 0
if     ($cpuNome -match 'Core.*i9')            { $tdp = 125 }
elseif ($cpuNome -match 'Core.*i7')            { $tdp = 95 }
elseif ($cpuNome -match 'Core.*i5')            { $tdp = 65 }
elseif ($cpuNome -match 'Core.*i3')            { $tdp = 60 }
elseif ($cpuNome -match 'Ryzen 9')             { $tdp = 105 }
elseif ($cpuNome -match 'Ryzen 7')             { $tdp = 85 }
elseif ($cpuNome -match 'Ryzen 5')             { $tdp = 65 }
elseif ($cpuNome -match 'Ryzen 3')             { $tdp = 65 }
elseif ($cpuNome -match 'Xeon')                { $tdp = 120 }
elseif ($cpuNome -match 'Celeron|Pentium|Athlon') { $tdp = 45 }
else                                           { $tdp = 10 + 8 * $nucleos }
if ($cpuNome -match '\d{4,5}(U|Y)\b|Ryzen.*\dU\b') { $tdp = 15 }
elseif ($cpuNome -match '\d{4,5}(H|HQ|HK|HX)\b|Ryzen.*\d(H|HS|HX)\b') { $tdp = 45 }
if ($notebook -and $tdp -gt 45) { $tdp = 45 }
$cpuOcioso = [math]::Max(5, $tdp * 0.10)

$gpuNome = ''
$placas = @(Get-CimInstance Win32_VideoController)
foreach ($p in $placas) { if ($p.Name -match 'NVIDIA|GeForce|Radeon RX|Radeon Pro|Arc ') { $gpuNome = $p.Name } }
$gpuDedicada = ($gpuNome -ne '')
if (-not $gpuDedicada -and $placas.Count -gt 0) { $gpuNome = ('' + $placas[0].Name) }
$gpuMax = 8; $gpuOciosa = 3
if ($gpuDedicada) {
    $gpuMax = 120; $gpuOciosa = 12
    if ($gpuNome -match '4090|3090|7900')             { $gpuMax = 350; $gpuOciosa = 20 }
    elseif ($gpuNome -match '4080|3080|7800|6800')    { $gpuMax = 250; $gpuOciosa = 18 }
    elseif ($gpuNome -match '4070|3070|3060|7700|6700|2080|2070') { $gpuMax = 170; $gpuOciosa = 14 }
    elseif ($gpuNome -match '1050|1650|1630|6500|6400|3050|GT ') { $gpuMax = 75; $gpuOciosa = 8 }
    elseif ($gpuNome -match '1060|1660|2060|4060|6600|1070') { $gpuMax = 130; $gpuOciosa = 10 }
}
$smi = $null
foreach ($c in @('nvidia-smi.exe', "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe", "$env:SystemRoot\System32\nvidia-smi.exe")) {
    $g = Get-Command $c -CommandType Application -ErrorAction SilentlyContinue
    if ($g) { $smi = $g.Source; break }
}

$pentes = @(Get-CimInstance Win32_PhysicalMemory)
$ramW = 3.0 * [math]::Max(1, $pentes.Count)
if ($notebook) { $ramW = 2.0 * [math]::Max(1, $pentes.Count) }

$discosW = 0.0; $discosTxt = @()
$fis = @(Get-PhysicalDisk)
if ($fis.Count -eq 0) { $discosW = 4.0; $discosTxt += 'disco' }
foreach ($d in $fis) {
    if ($d.BusType -eq 'NVMe')       { $discosW += 3.5; $discosTxt += 'NVMe' }
    elseif ($d.MediaType -eq 'HDD')  { $discosW += 6.5; $discosTxt += 'HD' }
    elseif ($d.MediaType -eq 'SSD')  { $discosW += 2.5; $discosTxt += 'SSD' }
    else                             { $discosW += 4.0; $discosTxt += 'disco' }
}
$baseW = 25.0; $eficiencia = 0.87
if ($notebook) { $baseW = 8.0; $eficiencia = 0.88 }

# ---------------- Uma medicao ----------------

function Read-WattchaNvidia([string]$Executable) {
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = $Executable; $start.Arguments = '--query-gpu=power.draw --format=csv,noheader,nounits'
    $start.UseShellExecute = $false; $start.RedirectStandardOutput = $true; $start.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($start)
    try {
        $out = $p.StandardOutput.ReadToEndAsync()
        if (-not $p.WaitForExit(900)) { $p.Kill(); return @() }
        if ($p.ExitCode -eq 0 -and $out.Wait(300)) { return ($out.Result -split '\r?\n' | Where-Object { $_.Trim() }) }
        return @()
    } finally { $p.Dispose() }
}
function Get-WattchaGpuPower($Lines) {
    $bad = 0; $sum = 0.0; $count = 0
    foreach ($line in $Lines) {
        $n = 0.0
        if ([double]::TryParse(([string]$line).Trim().Replace(',', '.'), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$n) -and
            $n -ge 0 -and -not [double]::IsInfinity($n) -and -not [double]::IsNaN($n)) { $sum += $n; $count++ }
        else { $bad++ }
    }
    return [pscustomobject]@{ Watts = $sum; Valid = $count; Invalid = $bad }
}
function Medir($monitorW, $calibracao) {
    $carga = $null; $fonteCpu = 'ociosidade estimada (sem contador)'
    $pi = Get-CimInstance Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'" -OperationTimeoutSec 2 -ErrorAction SilentlyContinue
    if ($pi -and $null -ne $pi.PercentProcessorUtility) { $carga = [double]$pi.PercentProcessorUtility; $fonteCpu = 'utilizacao do Windows' }
    if ($null -eq $carga) {
        $po = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -OperationTimeoutSec 2 -ErrorAction SilentlyContinue
        if ($po -and $null -ne $po.PercentProcessorTime) { $carga = [double]$po.PercentProcessorTime; $fonteCpu = 'utilizacao do Windows' }
    }
    $cpuCarga = if ($null -eq $carga) { 0 } else { [math]::Max(0, [math]::Min(100, $carga)) }
    $cpuW = $script:cpuOcioso + ($script:tdp - $script:cpuOcioso) * ($cpuCarga / 100.0)
    $gpuW = $null; $fonte = 'estimativa'
    if ($script:smi) {
        try {
            $draw = Get-WattchaGpuPower @(Read-WattchaNvidia $script:smi)
            if ($draw.Valid -gt 0) {
                $gpuW = $draw.Watts; $fonte = "$($draw.Valid) GPU(s): sensor NVIDIA"
                if ($draw.Invalid) { $fonte += " ($($draw.Invalid) sem sensor; parcial)" }
            }
        } catch {}
    }
    if ($null -eq $gpuW) {
        $uso = 0.0
        $eng = Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -OperationTimeoutSec 2 -ErrorAction SilentlyContinue
        if ($eng) { foreach ($e in $eng) { if ($e.Name -match 'engtype_(3D|Compute|VideoDecode|VideoEncode)') { $uso += [double]$e.UtilizationPercentage } } }
        $gpuW = $script:gpuOciosa + ($script:gpuMax - $script:gpuOciosa) * ([math]::Min(100, $uso) / 100.0)
    }
    $interno = $cpuW + $gpuW + $script:ramW + $script:discosW + $script:baseW
    $parede = (($interno / $script:eficiencia) + $monitorW) * $calibracao
    return [pscustomobject]@{ Parede = $parede; Carga = $carga; CpuW = $cpuW; FonteCpu = $fonteCpu; GpuW = $gpuW; Fonte = $fonte; At = [DateTimeOffset]::Now }
}

function Numero($texto, $padrao) {
    $t = ('' + $texto) -replace 'R\$', '' -replace ',', '.'
    $v = 0.0
    if ([double]::TryParse($t.Trim(), [Globalization.NumberStyles]::Float, $script:inv, [ref]$v) -and $v -ge 0 -and -not [double]::IsInfinity($v) -and -not [double]::IsNaN($v)) { return $v }
    return $padrao
}
function Reais($v) { return 'R$ ' + ('{0:N2}' -f $v) }

# ---------------- Janela ----------------
$fundo = [Drawing.Color]::FromArgb(24, 18, 46)
$painel = [Drawing.Color]::FromArgb(40, 32, 74)
$amarelo = [Drawing.Color]::FromArgb(255, 193, 69)
$verde = [Drawing.Color]::FromArgb(110, 231, 140)
$rosa = [Drawing.Color]::FromArgb(255, 107, 129)
$claro = [Drawing.Color]::FromArgb(230, 226, 245)
$suave = [Drawing.Color]::FromArgb(160, 152, 190)
$escuro = [Drawing.Color]::FromArgb(24, 18, 46)

$f = New-Object Windows.Forms.Form
$f.Text = 'Wattcha - energia e desempenho do PC'
$f.ClientSize = New-Object Drawing.Size(540, 680)
$f.StartPosition = 'CenterScreen'
$f.FormBorderStyle = 'FixedSingle'; $f.MaximizeBox = $false
$f.BackColor = $fundo; $f.ForeColor = $claro
$f.Font = New-Object Drawing.Font('Segoe UI', 10)

$script:pai = $f
function Rotulo($texto, $x, $y, $w, $h, $tam, $cor, $negrito) {
    $l = New-Object Windows.Forms.Label
    $l.Text = $texto; $l.Location = New-Object Drawing.Point($x, $y); $l.Size = New-Object Drawing.Size($w, $h)
    $estilo = [Drawing.FontStyle]::Regular; if ($negrito) { $estilo = [Drawing.FontStyle]::Bold }
    $l.Font = New-Object Drawing.Font('Segoe UI', $tam, $estilo); $l.ForeColor = $cor; $l.BackColor = [Drawing.Color]::Transparent
    $script:pai.Controls.Add($l); return $l
}
function Caixa($texto, $x, $y, $w) {
    $t = New-Object Windows.Forms.TextBox
    $t.Text = $texto; $t.Location = New-Object Drawing.Point($x, $y); $t.Size = New-Object Drawing.Size($w, 28)
    $t.BackColor = $painel; $t.ForeColor = [Drawing.Color]::White; $t.BorderStyle = 'FixedSingle'
    $t.Font = New-Object Drawing.Font('Segoe UI', 11, [Drawing.FontStyle]::Bold)
    $script:pai.Controls.Add($t); return $t
}
function Botao($texto, $x, $y, $w, $h, $cor, $corTexto, $tam) {
    $b = New-Object Windows.Forms.Button
    $b.Text = $texto; $b.Location = New-Object Drawing.Point($x, $y); $b.Size = New-Object Drawing.Size($w, $h)
    $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 0
    $b.BackColor = $cor; $b.ForeColor = $corTexto
    $b.Font = New-Object Drawing.Font('Segoe UI', $tam, [Drawing.FontStyle]::Bold); $b.Cursor = 'Hand'
    $script:pai.Controls.Add($b); return $b
}

$souAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

[void](Rotulo 'WATTCHA' 20 8 500 34 17 $amarelo $true)
[void](Rotulo 'Vigie quanto o PC gasta, deixe ele mais rapido e limpe o lixo' 20 40 500 20 9.5 $suave $false)

# ---- aviso de administrador ----
if ($souAdmin) {
    [void](Rotulo 'Rodando como administrador: todas as funcoes liberadas.' 20 66 500 22 9 $verde $true)
} else {
    $lAdm = Rotulo 'Abra como administrador (botao direito > Executar como administrador) para liberar a limpeza completa e a hibernacao.' 20 62 360 34 8.5 $amarelo $true
    $bAdm = Botao 'REABRIR COMO ADMINISTRADOR' 388 64 132 30 $amarelo $escuro 7.5
    $bAdm.Add_Click({
        try {
            Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $PSCommandPath + '" -AguardarFechar') -ErrorAction Stop
            $script:sair = $true
            $f.Close()
        } catch {}
    })
}

# ---- abas ----
$abaBtn = @()
$abaBtn += Botao 'MEDIDOR' 20 100 96 32 $amarelo $escuro 8
$abaBtn += Botao 'DESEMPENHO' 121 100 96 32 $painel $claro 8
$abaBtn += Botao 'LIMPEZA' 222 100 96 32 $painel $claro 8
$abaBtn += Botao 'HIBERNAR' 323 100 96 32 $painel $claro 8
$abaBtn += Botao 'AJUSTES' 424 100 96 32 $painel $claro 8

$paginas = @()
for ($i = 0; $i -lt 5; $i++) {
    $pn = New-Object Windows.Forms.Panel
    $pn.Location = New-Object Drawing.Point(0, 140); $pn.Size = New-Object Drawing.Size(540, 540)
    $pn.BackColor = $fundo; $pn.AutoScroll = $false
    $f.Controls.Add($pn); $paginas += $pn
}
function MostrarAba($n) {
    for ($i = 0; $i -lt 5; $i++) {
        $script:paginas[$i].Visible = ($i -eq $n)
        if ($i -eq $n) { $script:abaBtn[$i].BackColor = $script:amarelo; $script:abaBtn[$i].ForeColor = $script:escuro }
        else { $script:abaBtn[$i].BackColor = $script:painel; $script:abaBtn[$i].ForeColor = $script:claro }
    }
}
for ($i = 0; $i -lt 5; $i++) {
    $abaBtn[$i].Tag = $i
    $abaBtn[$i].Add_Click({ param($quem, $ev) MostrarAba ([int]$quem.Tag) })
}

# =====================================================================
#  ABA 1 - MEDIDOR
# =====================================================================
$p1 = $paginas[0]
$script:pai = $p1
$bVivo = Botao 'AO VIVO' 20 0 245 28 $amarelo $escuro 9.5
$bHist = Botao 'HISTORICO (dia a dia)' 275 0 245 28 $painel $claro 9.5
$pLive = New-Object Windows.Forms.Panel
$pLive.Location = New-Object Drawing.Point(0, 32); $pLive.Size = New-Object Drawing.Size(540, 508); $pLive.BackColor = $fundo
$pHist = New-Object Windows.Forms.Panel
$pHist.Location = New-Object Drawing.Point(0, 32); $pHist.Size = New-Object Drawing.Size(540, 508); $pHist.BackColor = $fundo; $pHist.Visible = $false
$p1.Controls.Add($pLive); $p1.Controls.Add($pHist)

# ----- AO VIVO -----
$script:pai = $pLive
[void](Rotulo 'Preco do kWh (R$)' 20 4 120 20 9 $suave $false)
[void](Rotulo 'Horas/dia' 148 4 100 20 9 $suave $false)
[void](Rotulo 'Monitor (W)' 276 4 100 20 9 $suave $false)
$tTarifa = Caixa $cfg.Tarifa 20 26 110
$tHoras = Caixa $cfg.Horas 148 26 110
$tMonitor = Caixa $cfg.Monitor 276 26 103
[void](Rotulo 'Ajuste tomada (%)' 402 4 124 20 9 $suave $false)
$tCalibracao = Caixa $cfg.Calibracao 402 26 108
$tTarifa.Add_Leave({ SalvarCfg }); $tHoras.Add_Leave({ SalvarCfg }); $tMonitor.Add_Leave({ SalvarCfg }); $tCalibracao.Add_Leave({ SalvarCfg })

$btn = Botao 'INICIAR' 20 62 500 44 $amarelo $escuro 14

$box = New-Object Windows.Forms.Panel
$box.Location = New-Object Drawing.Point(20, 116); $box.Size = New-Object Drawing.Size(500, 312); $box.BackColor = $painel
$pLive.Controls.Add($box)
$script:pai = $box
[void](Rotulo 'GASTO ESTIMADO POR MES' 16 10 468 20 9 $suave $true)
$lMes = Rotulo 'R$ --' 16 28 468 64 36 $verde $true
$lKwhMes = Rotulo '-- kWh por mes' 16 94 468 24 12 $claro $false
[void](Rotulo 'AGORA' 16 130 150 18 8.5 $suave $true)
[void](Rotulo 'MEDIA' 176 130 150 18 8.5 $suave $true)
[void](Rotulo 'POR DIA' 336 130 150 18 8.5 $suave $true)
$lAgora = Rotulo '-- W' 16 148 155 34 18 $claro $true
$lMedia = Rotulo '-- W' 176 148 155 34 18 $claro $true
$lDia = Rotulo 'R$ --' 336 148 155 34 18 $claro $true
[void](Rotulo 'CONSUMO DESDE QUE INICIOU' 16 196 230 18 8.5 $suave $true)
[void](Rotulo 'CUSTO DESDE QUE INICIOU' 260 196 230 18 8.5 $suave $true)
$lKwhAc = Rotulo '0,000 kWh' 16 214 240 34 18 $claro $true
$lCustoAc = Rotulo 'R$ 0,00' 260 214 230 34 18 $claro $true
$lDetalhe = Rotulo 'Clique em INICIAR.' 16 260 468 44 9 $suave $false

$lDadosAviso = Rotulo ('' + $script:avisoDados) 20 480 500 22 8.5 $amarelo $false

$script:pai = $pLive
[void](Rotulo ('Este PC -> Processador: ' + $cpuNome + '   |   Video: ' + $gpuNome) 20 434 500 30 8.5 $suave $false)
[void](Rotulo 'Estimativa feita com as pecas DESTE computador. Troque o preco do kWh pelo da sua conta de luz: valor total da conta dividido pelos kWh consumidos.' 20 466 500 34 8 $suave $false)

# ----- HISTORICO -----
$script:pai = $pHist
$sumBox = New-Object Windows.Forms.Panel
$sumBox.Location = New-Object Drawing.Point(20, 0); $sumBox.Size = New-Object Drawing.Size(500, 92); $sumBox.BackColor = $painel
$pHist.Controls.Add($sumBox)
$script:pai = $sumBox
[void](Rotulo 'MEDIA DE CONSUMO POR DIA' 16 8 468 18 8.5 $suave $true)
$lHistMedia = Rotulo 'sem dados ainda' 16 26 468 34 18 $verde $true
$lHistTotal = Rotulo '' 16 64 468 22 9 $suave $false
$script:pai = $pHist
$lv = New-Object Windows.Forms.ListView
$lv.Location = New-Object Drawing.Point(20, 100); $lv.Size = New-Object Drawing.Size(500, 322)
$lv.View = 'Details'; $lv.FullRowSelect = $true; $lv.HideSelection = $false; $lv.BorderStyle = 'None'
$lv.BackColor = $painel; $lv.ForeColor = $claro; $lv.Font = New-Object Drawing.Font('Segoe UI', 9.5)
$lv.HeaderStyle = 'Nonclickable'
[void]$lv.Columns.Add('Data', 128)
[void]$lv.Columns.Add('Tempo ligado', 92)
[void]$lv.Columns.Add('Consumo', 82)
[void]$lv.Columns.Add('Media', 66)
[void]$lv.Columns.Add('Gasto no dia', 112)
$pHist.Controls.Add($lv)
$bApagaHist = Botao 'APAGAR HISTORICO' 20 430 200 30 $painel $claro 8.5
$lHistNota = Rotulo 'Tempo ligado = tempo em que o programa ficou medindo (nao conta o PC hibernado ou desligado). Para o historico ficar completo, deixe abrir junto com o Windows (aba AJUSTES).' 20 466 500 38 8 $suave $false

function MostrarSub($qual) {
    if ($qual -eq 'hist') {
        $script:pLive.Visible = $false; $script:pHist.Visible = $true
        $script:bHist.BackColor = $script:amarelo; $script:bHist.ForeColor = $script:escuro
        $script:bVivo.BackColor = $script:painel; $script:bVivo.ForeColor = $script:claro
        AtualizarHistorico
    } else {
        $script:pHist.Visible = $false; $script:pLive.Visible = $true
        $script:bVivo.BackColor = $script:amarelo; $script:bVivo.ForeColor = $script:escuro
        $script:bHist.BackColor = $script:painel; $script:bHist.ForeColor = $script:claro
    }
}
$bVivo.Add_Click({ MostrarSub 'vivo' })
$bHist.Add_Click({ MostrarSub 'hist' })

# =====================================================================
#  ABA 2 - DESEMPENHO
# =====================================================================
$p2 = $paginas[1]
$script:pai = $p2


function Invoke-WattchaPower([string[]]$Arguments) {
    $output = & powercfg.exe @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw ('powercfg falhou (' + $LASTEXITCODE + '): ' + ($Arguments -join ' ')) }
    return ($output -join [Environment]::NewLine)
}
function PlanoAtivo {
    $t = Invoke-WattchaPower @('/getactivescheme')
    $m = [regex]::Match($t, '(?i)[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}')
    if (-not $m.Success) { throw 'Windows nao informou o plano ativo' }
    [pscustomobject]@{ Guid = $m.Value; Nome = [regex]::Match($t, '\(([^)]+)\)').Groups[1].Value }
}
$pastaCfg = $pastaDados
$arqAntes = Join-Path $pastaCfg 'antes.xml'
$RegItens = @(
    @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'; N = 'EnableTransparency' },
    @{ P = 'HKCU:\Software\Microsoft\GameBar'; N = 'AutoGameModeEnabled' },
    @{ P = 'HKCU:\Software\Microsoft\GameBar'; N = 'AllowAutoGameMode' },
    @{ P = 'HKCU:\System\GameConfigStore'; N = 'GameDVR_Enabled' },
    @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR'; N = 'AppCaptureEnabled' }
)
function LerRegWattcha($p, $n) {
    $key = if (Test-Path -LiteralPath $p -ErrorAction Stop) { Get-Item -LiteralPath $p -ErrorAction Stop }
    if (-not $key -or $key.GetValueNames() -notcontains $n) {
        return [pscustomobject]@{ P = $p; N = $n; Existe = $false; V = $null; Kind = $null }
    }
    [pscustomobject]@{ P = $p; N = $n; Existe = $true; V = $key.GetValue($n, $null, 'DoNotExpandEnvironmentNames'); Kind = [string]$key.GetValueKind($n) }
}
function DefReg($p, $n, $v, $kind = 'DWord') {
    if (-not (Test-Path -LiteralPath $p -ErrorAction Stop)) { New-Item -Path $p -Force -ErrorAction Stop | Out-Null }
    New-ItemProperty -LiteralPath $p -Name $n -Value $v -PropertyType $kind -Force -ErrorAction Stop | Out-Null
    $lido = LerRegWattcha $p $n
    if (-not $lido.Existe -or $lido.Kind -ne $kind -or
        (ConvertTo-Json -InputObject $lido.V -Compress) -cne (ConvertTo-Json -InputObject $v -Compress)) { throw ('Windows nao confirmou ' + $n) }
}
function SalvarEstadoEnergia($Estado) {
    $xml = [Management.Automation.PSSerializer]::Serialize($Estado, 6)
    Write-WattchaAtomicText $script:arqAntes $xml
}
function GuardarEstadoOriginal {
    if (Test-Path -LiteralPath $script:arqAntes) { return (Import-Clixml -LiteralPath $script:arqAntes -ErrorAction Stop) }
    $regs = @(foreach ($r in $script:RegItens) { LerRegWattcha $r.P $r.N })
    $estado = [pscustomobject]@{ Schema = 2; Plano = (PlanoAtivo).Guid; Regs = $regs }
    SalvarEstadoEnergia $estado
    return $estado
}
function Set-WattchaPlanVerified($guid, [scriptblock]$Power, [scriptblock]$ReadPlan) {
    $id = [guid]::Empty
    if (-not [guid]::TryParse($guid, [ref]$id) -or $id -eq [guid]::Empty) { throw 'plano original invalido' }
    & $Power @('/setactive', [string]$id) | Out-Null
    if ((& $ReadPlan).Guid -ne [string]$id) { throw 'Windows nao confirmou o plano solicitado' }
}
$script:chamarPower = { param([string[]]$a) Invoke-WattchaPower $a }
$script:lerPlano = { PlanoAtivo }
function Restore-WattchaEnergy($Estado, $Allowed, [scriptblock]$Power, [scriptblock]$ReadPlan,
                              [scriptblock]$ReadRegistry, [scriptblock]$WriteRegistry, [scriptblock]$RemoveRegistry) {
    if (-not $Estado -or @($Estado.Regs).Count -ne @($Allowed).Count) { throw 'backup incompleto' }
    foreach ($r in $Allowed) {
        $saved = @($Estado.Regs | Where-Object { $_.P -eq $r.P -and $_.N -eq $r.N })
        if ($saved.Count -ne 1 -or $saved[0].Existe -isnot [bool]) { throw 'backup de ajustes invalido' }
    }
    Set-WattchaPlanVerified $Estado.Plano $Power $ReadPlan
    foreach ($r in $Estado.Regs) {
        if ($r.Existe) {
            $kind = if ($Estado.Schema -eq 2) { [string]$r.Kind } else { 'DWord' }
            if ($kind -notin @('DWord','QWord','String','ExpandString','MultiString','Binary')) { throw 'tipo de valor inesperado' }
            & $WriteRegistry $r.P $r.N $r.V $kind | Out-Null
        } elseif ((& $ReadRegistry $r.P $r.N).Existe) { & $RemoveRegistry $r.P $r.N | Out-Null }
        $atual = & $ReadRegistry $r.P $r.N
        if ([bool]$atual.Existe -ne [bool]$r.Existe -or ($r.Existe -and
            ($atual.Kind -ne $kind -or (ConvertTo-Json -InputObject $atual.V -Compress) -cne (ConvertTo-Json -InputObject $r.V -Compress)))) {
            throw ('A restauracao nao foi confirmada para ' + $r.N)
        }
    }
}
function AtualizarModoAtual {
    try { $script:lModoAtual.Text = 'Plano de energia agora: ' + (PlanoAtivo).Nome }
    catch { $script:lModoAtual.Text = 'Nao consegui verificar o plano de energia atual.' }
}
function AplicarModo($modo) {
    $estado = $null
    $extra = ''
    try {
        $estado = GuardarEstadoOriginal
        if ($estado.Schema -ne 2) { throw 'Restaure primeiro o estado anterior de uma versao antiga.' }
        if ($modo -eq 'equilibrado') {
            Set-WattchaPlanVerified '381b4222-f694-41f0-9685-ff5bb260df2e' $script:chamarPower $script:lerPlano
            DefReg $script:RegItens[0].P $script:RegItens[0].N 1
            $nomeModo = 'EQUILIBRADO'
        } elseif ($modo -eq 'alto') {
            Set-WattchaPlanVerified '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' $script:chamarPower $script:lerPlano
            $nomeModo = 'ALTO DESEMPENHO'
        } else {
            try { Set-WattchaPlanVerified 'e9a42b02-d5df-448d-aa00-03f14749eb61' $script:chamarPower $script:lerPlano }
            catch {
                Set-WattchaPlanVerified '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' $script:chamarPower $script:lerPlano
                $extra = ' (usando Alto desempenho; Maximo indisponivel)'
            }
            $values = @(0,1,1,0,0)
            for ($i=0; $i -lt $values.Count; $i++) { DefReg $script:RegItens[$i].P $script:RegItens[$i].N $values[$i] }
            $nomeModo = 'GAMING'
        }
        # Do not change per-plan disk timeouts: they belong to the user.
        AtualizarModoAtual
        $script:lResultadoPerf.ForeColor = $script:verde
        $script:lResultadoPerf.Text = 'Modo ' + $nomeModo + ' confirmado.' + $extra
    } catch {
        $script:lResultadoPerf.ForeColor = $script:amarelo
        $reason = $_.Exception.Message
        $note = 'Use Restaurar se houve mudanca parcial.'
        if ($estado -and $estado.Schema -eq 2) {
            try {
                Restore-WattchaEnergy $estado $script:RegItens $script:chamarPower $script:lerPlano { param($p,$n) LerRegWattcha $p $n } { param($p,$n,$v,$k) DefReg $p $n $v $k } { param($p,$n) Remove-ItemProperty -LiteralPath $p -Name $n -ErrorAction Stop }
                Remove-Item -LiteralPath $script:arqAntes -Force -ErrorAction Stop
                $note = 'Estado original confirmado.'
            } catch { $note = 'Nao confirmei o retorno; backup preservado.' }
        }
        AtualizarModoAtual
        $script:lResultadoPerf.Text = 'Modo nao confirmado: ' + $reason + '. ' + $note
    }
}
function RestaurarModo {
    if (-not (Test-Path -LiteralPath $script:arqAntes)) { $script:lResultadoPerf.Text = 'Nada para restaurar.'; return }
    try {
        $a = Import-Clixml -LiteralPath $script:arqAntes -ErrorAction Stop
        Restore-WattchaEnergy $a $script:RegItens $script:chamarPower $script:lerPlano { param($p,$n) LerRegWattcha $p $n } { param($p,$n,$v,$k) DefReg $p $n $v $k } { param($p,$n) Remove-ItemProperty -LiteralPath $p -Name $n -ErrorAction Stop }
        Remove-Item -LiteralPath $script:arqAntes -Force -ErrorAction Stop
        AtualizarModoAtual
        $script:lResultadoPerf.ForeColor = $script:verde
        $script:lResultadoPerf.Text = if ($a.Schema -eq 2) { 'Plano e ajustes originais confirmados.' } else {
            'Plano e ajustes restaurados. O backup antigo nao guardava o tempo de desligamento do disco.'
        }
    } catch {
        $script:lResultadoPerf.ForeColor = $script:amarelo
        $script:lResultadoPerf.Text = 'Restauracao nao confirmada; backup preservado. ' + $_.Exception.Message
    }
}

[void](Rotulo 'Escolha o modo. Um clique e o PC fica pronto.' 20 4 500 22 10.5 $claro $true)
$lModoAtual = Rotulo 'Plano de energia agora: ...' 20 28 500 20 9 $suave $false

function Cartao($y, $titulo, $corTitulo, $energia, $desc, $muda, $modo) {
    $c = New-Object Windows.Forms.Panel
    $c.Location = New-Object Drawing.Point(20, $y); $c.Size = New-Object Drawing.Size(500, 118); $c.BackColor = $script:painel
    $script:p2.Controls.Add($c)
    $script:pai = $c
    [void](Rotulo $titulo 14 8 280 26 13 $corTitulo $true)
    $le = Rotulo $energia 260 12 228 20 8.5 $script:suave $true
    $le.TextAlign = 'MiddleRight'
    [void](Rotulo $desc 14 36 472 22 9.5 $script:claro $false)
    [void](Rotulo $muda 14 58 366 58 8.5 $script:suave $false)
    $b = Botao 'APLICAR' 388 66 98 40 $script:amarelo $script:escuro 10
    $b.Add_Click({ AplicarModo $modo }.GetNewClosure())
    $script:pai = $script:p2
}
Cartao 52 'Equilibrado' $verde 'Gasta pouca energia' 'Dia a dia: acelera quando precisa e economiza quando esta parado.' ("O que muda:`r`n- Plano de energia: Equilibrado`r`n- Transparencias do Windows ligadas") 'equilibrado'
Cartao 176 'Alto desempenho' $amarelo 'Gasta mais energia' 'Trabalho pesado: abrir e editar rapido, o processador fica sempre pronto.' ("O que muda:`r`n- Plano de energia: Alto desempenho`r`n- Mantem os ajustes de disco do plano") 'alto'
Cartao 300 'Gaming' $rosa 'Gasta o maximo de energia' 'Para jogar (ex.: AION2): tira peso do Windows e libera o PC para o jogo.' ("O que muda:`r`n- Plano Desempenho Maximo + Modo Jogo ligado`r`n- Gravacao de tela do Xbox/Game Bar desligada`r`n- Transparencias do Windows desligadas") 'gaming'

$bRestaurar = Botao 'VOLTAR COMO ESTAVA ANTES' 20 424 500 38 $painel $claro 10
$bRestaurar.Add_Click({ RestaurarModo })
$lResultadoPerf = Rotulo 'Nenhum modo aplicado ainda.' 20 470 500 24 10 $verde $true
[void](Rotulo 'Nao mexe em programas, arquivos, jogos nem no Docker. Tudo isso volta ao normal no botao acima.' 20 498 500 34 8.5 $suave $false)

# =====================================================================
#  ABA 3 - LIMPEZA
# =====================================================================
$p3 = $paginas[2]
$script:pai = $p3

# Moderada = 1 (so o essencial) | Agressiva = tudo
$limpeza = @(
    @{ Nome = 'Temporarios do seu usuario'; Desc = 'Sobras de programas que ja fecharam. Seguro.'; Pastas = @("$env:LOCALAPPDATA\Temp"); Admin = $false; Tipo = 'pastas'; Moderada = $true },
    @{ Nome = 'Temporarios do Windows'; Desc = 'Sobras do sistema. Seguro. (precisa de administrador)'; Pastas = @("$env:SystemRoot\Temp"); Admin = $true; Tipo = 'pastas'; Moderada = $true },
    @{ Nome = 'Cache dos navegadores'; Desc = 'Chrome, Edge, Brave e Firefox. NAO apaga senhas, logins nem historico. Feche-os antes.'; Admin = $false; Tipo = 'pastas'; Moderada = $true;
       Pastas = @("$env:LOCALAPPDATA\Google\Chrome\User Data\*\Cache", "$env:LOCALAPPDATA\Google\Chrome\User Data\*\Code Cache", "$env:LOCALAPPDATA\Google\Chrome\User Data\*\GPUCache",
                  "$env:LOCALAPPDATA\Microsoft\Edge\User Data\*\Cache", "$env:LOCALAPPDATA\Microsoft\Edge\User Data\*\Code Cache", "$env:LOCALAPPDATA\Microsoft\Edge\User Data\*\GPUCache",
                  "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data\*\Cache", "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data\*\Code Cache", "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data\*\GPUCache",
                  "$env:LOCALAPPDATA\Mozilla\Firefox\Profiles\*\cache2") },
    @{ Nome = 'Downloads do Windows Update'; Desc = 'Arquivos de atualizacao ja usados. (precisa de administrador)'; Pastas = @("$env:SystemRoot\SoftwareDistribution\Download"); Admin = $true; Tipo = 'pastas'; Moderada = $true },
    @{ Nome = 'Relatorios de erro do Windows'; Desc = 'Registros de travamentos antigos. (precisa de administrador)'; Admin = $true; Tipo = 'pastas'; Moderada = $true;
       Pastas = @("$env:ProgramData\Microsoft\Windows\WER\ReportArchive", "$env:ProgramData\Microsoft\Windows\WER\ReportQueue", "$env:LOCALAPPDATA\Microsoft\Windows\WER") },
    @{ Nome = 'Cache de jogos e video (shaders)'; Desc = 'So na AGRESSIVA. Refeito sozinho; o 1o jogo depois pode abrir mais lento.'; Admin = $false; Tipo = 'pastas'; Moderada = $false;
       Pastas = @("$env:LOCALAPPDATA\D3DSCache", "$env:LOCALAPPDATA\NVIDIA\DXCache", "$env:LOCALAPPDATA\NVIDIA\GLCache", "$env:LOCALAPPDATA\AMD\DxCache") },
    @{ Nome = 'Cache de entrega do Windows'; Desc = 'So na AGRESSIVA. Copias de atualizacoes para outros PCs. (administrador)'; Pastas = @("$env:SystemRoot\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache"); Admin = $true; Tipo = 'pastas'; Moderada = $false },
    @{ Nome = 'Cache de internet (DNS)'; Desc = 'So na AGRESSIVA. Esquece enderecos de sites guardados; volta sozinho.'; Pastas = @(); Admin = $false; Tipo = 'dns'; Moderada = $false },
    @{ Nome = 'Esvaziar a Lixeira'; Desc = 'ATENCAO: apaga de vez o que esta na lixeira. Sempre desmarcado: marque se quiser.'; Pastas = @(); Admin = $false; Tipo = 'lixeira'; Moderada = $false }
)

function TamTxt($b) {
    if ($b -ge 1GB) { return ('{0:N2} GB' -f ($b / 1GB)) }
    if ($b -ge 1MB) { return ('{0:N0} MB' -f ($b / 1MB)) }
    if ($b -gt 0) { return ('{0:N0} KB' -f ($b / 1KB)) }
    return '0'
}

# Planning and deletion are separate. Only files from the reviewed plan can be removed.
function Test-WattchaCleanPath($Path) {
    if ($Path -notmatch '^[A-Za-z]:\\') { return $false }
    $p = [IO.Path]::GetFullPath($Path)
    while ($p) {
        $it = Get-Item -LiteralPath $p -Force -ErrorAction Stop
        if ($it.PSProvider.Name -ne 'FileSystem' -or ($it.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
        $p = [IO.Path]::GetDirectoryName($p)
    }
    return $true
}
function New-WattchaCleanPlan($Patterns, [datetime]$Cutoff, [int]$Limit = 5000) {
    $seen = @{}; $rows = New-Object 'Collections.Generic.List[object]'
    $ignored = 0; $limited = $false
    foreach ($pattern in $Patterns) {
        $roots = if ($pattern -match '\*') { @(Get-Item -Path $pattern -Force -ErrorAction SilentlyContinue) } else { @(Get-Item -LiteralPath $pattern -Force -ErrorAction SilentlyContinue) }
        foreach ($root in $roots) {
            try { if (-not $root.PSIsContainer -or -not (Test-WattchaCleanPath $root.FullName)) { $ignored++; continue } }
            catch { $ignored++; continue }
            $pending = New-Object 'Collections.Generic.Stack[string]'
            $pending.Push($root.FullName)
            while ($pending.Count -gt 0 -and -not $limited) {
                $dir = $pending.Pop()
                try {
                    if (-not (Test-WattchaCleanPath $dir)) { $ignored++; continue }
                    $children = @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop)
                } catch { $ignored++; continue }
                foreach ($file in $children) {
                    if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { $ignored++; continue }
                    if ($file.PSIsContainer) { $pending.Push($file.FullName); continue }
                    if ($seen.ContainsKey($file.FullName)) { continue }
                    $seen[$file.FullName] = $true
                    if ($file.LastWriteTimeUtc -gt $Cutoff -or ($file.Attributes -band [IO.FileAttributes]::ReadOnly)) { $ignored++; continue }
                    if ($rows.Count -ge $Limit) { $limited = $true; break }
                    $rows.Add([pscustomobject]@{
                        Root = $root.FullName; Path = $file.FullName; Bytes = [long]$file.Length
                        Modified = $file.LastWriteTimeUtc.Ticks; Created = $file.CreationTimeUtc.Ticks
                    })
                }
            }
        }
    }
    return [pscustomobject]@{ Rows = @($rows.ToArray()); Ignored = $ignored; Limited = $limited }
}
function Invoke-WattchaCleanPlan($Rows, [datetime]$Cutoff, [scriptblock]$RemoveFile = { param($p) Remove-Item -LiteralPath $p -ErrorAction Stop }) {
    $fails = New-Object 'Collections.Generic.List[string]'
    $removed = 0; $bytes = [long]0
    foreach ($row in $Rows) {
        try {
            $root = [IO.Path]::GetFullPath($row.Root).TrimEnd('\') + '\'
            $path = [IO.Path]::GetFullPath($row.Path)
            if (-not $path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase) -or -not (Test-WattchaCleanPath $path)) { throw 'caminho mudou ou e um link' }
            $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
            if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReadOnly) -or $item.LastWriteTimeUtc -gt $Cutoff -or
                $item.LastWriteTimeUtc.Ticks -ne $row.Modified -or $item.CreationTimeUtc.Ticks -ne $row.Created -or $item.Length -ne $row.Bytes) {
                throw 'arquivo alterado depois da analise'
            }
            # No recursive deletion. If another program is using it, leave it alone.
            $handle = [IO.File]::Open($path, 'Open', 'Read', 'None')
            try { if ($handle.Length -ne $row.Bytes) { throw 'arquivo alterado' } }
            finally { $handle.Dispose() }
            if (-not (Test-WattchaCleanPath $path)) { throw 'caminho alterado' }
            & $RemoveFile $path | Out-Null
            if (Test-Path -LiteralPath $path) { throw 'arquivo nao removido' }
            $removed++; $bytes += $row.Bytes
        } catch { $fails.Add($row.Path + ': ' + $_.Exception.Message) }
    }
    return [pscustomobject]@{ Removed = $removed; Bytes = $bytes; Failures = $fails.ToArray() }
}
function SelecionarItensLimpeza {
    for ($i = 0; $i -lt $script:limpeza.Count; $i++) {
        $it = $script:limpeza[$i]
        if ($script:checks[$i].Checked -and ($script:souAdmin -or -not $it.Admin)) { $it }
    }
}
function MostrarRevisaoLimpeza($Titulo, $Texto, [switch]$SomenteLer) {
    $janela = New-Object Windows.Forms.Form
    $janela.Text = $Titulo; $janela.Width = 750; $janela.Height = 525; $janela.StartPosition = 'CenterParent'
    $txt = New-Object Windows.Forms.TextBox
    $txt.Multiline = $true; $txt.ReadOnly = $true; $txt.ScrollBars = 'Both'; $txt.WordWrap = $false
    $txt.Dock = 'Fill'; $txt.Text = $Texto
    $botao = New-Object Windows.Forms.Button
    $botao.Dock = 'Bottom'; $botao.Height = 40
    $botao.Text = if ($SomenteLer) { 'Fechar' } else { 'Confirmar os itens acima' }
    $botao.DialogResult = 'OK'; $janela.Controls.Add($txt); $janela.Controls.Add($botao)
    try { return ($janela.ShowDialog($script:f) -eq 'OK') } finally { $janela.Dispose() }
}

function LivreC {
    $d = Get-PSDrive -Name C -ErrorAction SilentlyContinue
    if ($d) { return [double]$d.Free }
    return 0
}

# ---- escolha do tipo de limpeza ----
$bModM = Botao 'MODERADA (recomendada)' 20 0 245 34 $amarelo $escuro 10
$bModA = Botao 'AGRESSIVA' 275 0 245 34 $painel $claro 10
$lLegModo = Rotulo '' 20 38 500 30 8.5 $claro $false

$checks = @(); $lTams = @()
$y = 72
foreach ($it in $limpeza) {
    $cb = New-Object Windows.Forms.CheckBox
    $cb.Text = $it.Nome; $cb.Checked = $it.Moderada
    $cb.Location = New-Object Drawing.Point(20, $y); $cb.Size = New-Object Drawing.Size(360, 21)
    $cb.Font = New-Object Drawing.Font('Segoe UI', 9.5, [Drawing.FontStyle]::Bold); $cb.ForeColor = $claro; $cb.BackColor = [Drawing.Color]::Transparent
    $p3.Controls.Add($cb); $checks += $cb
    $lt = Rotulo '' 390 ($y + 1) 130 20 9.5 $verde $true
    $lt.TextAlign = 'MiddleRight'; $lTams += $lt
    [void](Rotulo $it.Desc 40 ($y + 19) 480 16 8 $suave $false)
    $y += 36
}
$lDisco = Rotulo '' 20 ($y + 2) 500 18 9.5 $claro $false
$bAnalisar = Botao 'ANALISAR' 20 ($y + 24) 170 40 $painel $claro 11
$bLimpar = Botao 'LIMPAR AGORA' 200 ($y + 24) 320 40 $amarelo $escuro 12
$lResLimpa = Rotulo '' 20 ($y + 70) 500 22 10 $verde $true
[void](Rotulo 'Nao mexe em documentos, fotos, musicas, jogos, downloads, senhas nem no Docker.' 20 ($y + 94) 500 18 8.5 $suave $false)

function SelecionarLimpeza($modo) {
    for ($i = 0; $i -lt $script:limpeza.Count; $i++) {
        $it = $script:limpeza[$i]
        if ($it.Tipo -in @('lixeira','dns')) { $script:checks[$i].Checked = $false; continue }
        $script:checks[$i].Checked = ($modo -eq 'agressiva') -or $it.Moderada
    }
    if ($modo -eq 'agressiva') {
        $script:bModA.BackColor = $script:amarelo; $script:bModA.ForeColor = $script:escuro
        $script:bModM.BackColor = $script:painel; $script:bModM.ForeColor = $script:claro
        $script:lLegModo.Text = 'AGRESSIVA: inclui arquivos com mais de 7 dias dos caches que o Windows e os jogos refazem sozinhos (o primeiro uso depois pode ser um pouco mais lento).'
    } else {
        $script:bModM.BackColor = $script:amarelo; $script:bModM.ForeColor = $script:escuro
        $script:bModA.BackColor = $script:painel; $script:bModA.ForeColor = $script:claro
        $script:lLegModo.Text = 'MODERADA: so sugere arquivos com mais de 7 dias. Revise os caminhos antes de confirmar.'
    }
}
$bModM.Add_Click({ SelecionarLimpeza 'moderada' })
$bModA.Add_Click({ SelecionarLimpeza 'agressiva' })
SelecionarLimpeza 'moderada'


function Analisar {
    $corte = [datetime]::UtcNow.AddDays(-7)
    $itens = @(SelecionarItensLimpeza)
    $plan = New-WattchaCleanPlan @($itens | Where-Object Tipo -eq 'pastas' | ForEach-Object { $_.Pastas }) $corte
    $bytes = ($plan.Rows | Measure-Object Bytes -Sum).Sum
    $extra = if ($plan.Limited) { ' (primeiros 5000)' } else { '' }
    $script:lDisco.Text = "$($plan.Rows.Count) candidato(s)$extra | $(TamTxt $bytes) | $($plan.Ignored) ignorado(s)"
    [pscustomobject]@{ Plan = $plan; Cutoff = $corte; Extras = @($itens | Where-Object Tipo -ne 'pastas') }
}
$bAnalisar.Add_Click({ $bAnalisar.Enabled = $false; try { [void](Analisar) } finally { $bAnalisar.Enabled = $true } })
$bLimpar.Add_Click({
    $bLimpar.Enabled = $false; $bAnalisar.Enabled = $false
    try {
        $r = Analisar
        $lista = @("Apenas arquivos do plano, com mais de 7 dias. Arquivos recentes, abertos durante a execucao ou em links sao ignorados.")
        $lista += @($r.Extras | ForEach-Object { 'ACAO ESPECIAL: ' + $_.Nome })
        $lista += @($r.Plan.Rows | ForEach-Object { ('{0,10}  {1}' -f (TamTxt $_.Bytes), $_.Path) })
        if (-not $r.Plan.Rows.Count -and -not $r.Extras.Count) { $lResLimpa.Text = 'Nao ha itens elegiveis.'; return }
        if (-not (MostrarRevisaoLimpeza 'Revisar limpeza antes de apagar' ($lista -join [Environment]::NewLine))) { return }
        $result = Invoke-WattchaCleanPlan $r.Plan.Rows $r.Cutoff
        $avisos = @($result.Failures)
        foreach ($it in $r.Extras) {
            try {
                if ($it.Tipo -eq 'dns') { & ipconfig /flushdns | Out-Null; if ($LASTEXITCODE -ne 0) { throw 'falha ao limpar DNS' } }
                if ($it.Tipo -eq 'lixeira') {
                    if ([Windows.Forms.MessageBox]::Show('Apagar permanentemente os itens da Lixeira?', 'Lixeira', 'YesNo', 'Warning') -eq 'Yes') {
                        Clear-RecycleBin -Force -ErrorAction Stop
                    }
                }
            } catch { $avisos += ($it.Nome + ': ' + $_.Exception.Message) }
        }
        $lResLimpa.ForeColor = if ($avisos.Count) { $amarelo } else { $verde }
        $lResLimpa.Text = "$($result.Removed) removido(s): $(TamTxt $result.Bytes) | $($avisos.Count) falha(s)"
        if ($avisos.Count) { [void](MostrarRevisaoLimpeza 'Itens preservados / falhas' ($avisos -join [Environment]::NewLine) -SomenteLer) }
    } catch { $lResLimpa.ForeColor = $amarelo; $lResLimpa.Text = 'Limpeza interrompida; os itens restantes foram preservados.' }
    finally { $bLimpar.Enabled = $true; $bAnalisar.Enabled = $true }
})

# =====================================================================
#  ABA 4 - HIBERNAR
# =====================================================================
$p4 = $paginas[3]
$script:pai = $p4

$script:TarefasHib = @('Wattcha-Hibernar', 'Wattcha-Acordar')
function HibLigada {
    $v = (Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -Name HibernateEnabled -ErrorAction SilentlyContinue).HibernateEnabled
    return ($v -eq 1)
}
function TextoHorarios {
    $txt = ''
    # so as 2 tarefas da hibernacao (nunca 'Wattcha-*', que pegaria tambem a 'Wattcha-Iniciar')
    foreach ($t in @(Get-ScheduledTask -TaskName $script:TarefasHib -ErrorAction SilentlyContinue)) {
        $hh = ''
        $sb = $null; if ($t.Triggers -and $t.Triggers.Count -gt 0) { $sb = $t.Triggers[0].StartBoundary }
        if ($sb) { try { $hh = ([datetime]$sb).ToString('HH:mm') } catch {} }
        $quem = 'hibernar'; if ($t.TaskName -like '*Acordar*') { $quem = 'solicitar despertar' }
        $txt += ('  ' + $quem + ' todo dia as ' + $hh + "`r`n")
    }
    if ($txt -eq '') { return 'Horarios agendados por este programa: nenhum.' }
    return ('Horarios agendados por este programa:' + "`r`n" + $txt)
}
function AtualizarHib {
    if (HibLigada) { $script:lHibStatus.Text = 'Hibernacao agora: LIGADA'; $script:lHibStatus.ForeColor = $script:verde }
    else { $script:lHibStatus.Text = 'Hibernacao agora: DESLIGADA'; $script:lHibStatus.ForeColor = $script:amarelo }
    $script:lHorarios.Text = TextoHorarios
}
function ExigeAdmin {
    if ($script:souAdmin) { return $true }
    $script:lHibRes.ForeColor = $script:amarelo
    $script:lHibRes.Text = 'Precisa do administrador: use o botao amarelo no topo da janela.'
    return $false
}

function BuscarTarefaWattcha($Nome) {
    $matched = @(Get-ScheduledTask -TaskPath '\' -ErrorAction Stop | Where-Object TaskName -eq $Nome)
    if ($matched.Count -gt 1) { throw 'tarefas duplicadas' }
    return $matched | Select-Object -First 1
}
function RemoverTarefaWattcha($Nome) {
    if (BuscarTarefaWattcha $Nome) { Unregister-ScheduledTask -TaskName $Nome -TaskPath '\' -Confirm:$false -ErrorAction Stop }
    if (BuscarTarefaWattcha $Nome) { throw ('A tarefa continua registrada: ' + $Nome) }
}
function RemoverTarefas {
    foreach ($nome in $script:TarefasHib) { RemoverTarefaWattcha $nome }
}
function Update-WattchaSchedulePair($Names, [scriptblock]$Snapshot, [scriptblock]$Write, [scriptblock]$Verify,
                                    [scriptblock]$Restore, [scriptblock]$Remove) {
    if (@($Names).Count -ne 2 -or $Names[0] -eq $Names[1]) { throw 'agenda incompleta' }
    $previous = @{}
    foreach ($name in $Names) { $previous[$name] = & $Snapshot $name }
    $changed = @()
    try {
        foreach ($name in $Names) {
            $changed += $name
            & $Write $name | Out-Null
        }
        foreach ($name in $Names) { if (-not (& $Verify $name)) { throw ('tarefa nao confirmada: ' + $name) } }
    } catch {
        $reason = $_.Exception.Message
        $rollback = @()
        foreach ($name in $changed) {
            try {
                if ($null -ne $previous[$name]) { & $Restore $name $previous[$name] | Out-Null }
                else { & $Remove $name | Out-Null }
                $state = & $Snapshot $name
                if ($state -cne $previous[$name]) { throw 'tarefa anterior nao foi confirmada' }
            } catch { $rollback += ($name + ': ' + $_.Exception.Message) }
        }
        if ($rollback.Count) { throw ('Falha na agenda e recuperacao incompleta: ' + ($rollback -join '; ') + ' | ' + $reason) }
        throw ('Agenda anterior preservada: ' + $reason)
    }
}

function HoraValida($t) {
    $t = ('' + $t).Trim()
    if ($t -match '^([01]?\d|2[0-3])[:h]([0-5]\d)$') {
        $hh = [int]$Matches[1]
        $mm = $Matches[2]
        return ('{0:00}:{1}' -f $hh, $mm)
    }
    return $null
}

[void](Rotulo 'HIBERNAR: o PC se desliga guardando tudo e volta igualzinho ao ligar.' 20 0 500 22 10 $claro $true)
$lHibStatus = Rotulo 'Hibernacao agora: ...' 20 24 500 22 11 $verde $true
[void](Rotulo 'Hibernar salva tudo o que esta aberto e desliga o PC, gastando quase zero de energia. Ao ligar, ele volta exatamente como estava. Gasta bem menos que deixar ligado a noite toda.' 20 48 500 42 8.5 $suave $false)

$bHibSim = Botao 'SIM, QUERO USAR' 20 96 245 40 $amarelo $escuro 10.5
$bHibNao = Botao 'NAO QUERO USAR' 275 96 245 40 $painel $claro 10.5
[void](Rotulo 'Liga a hibernacao agora. Depois voce pode marcar um horario para hibernar e solicitar despertar. Se nao marcar nenhum horario, so a hibernacao fica ligada e mais nada muda.' 20 140 245 74 8.5 $suave $false)
[void](Rotulo 'Desliga a hibernacao e apaga o arquivo "hiberfil.sys" (libera varios GB de disco). Tambem desliga a Inicializacao Rapida e remove horarios criados por este programa.' 275 140 245 74 8.5 $suave $false)

$lHibRes = Rotulo '' 20 218 500 34 10 $verde $true

$pHor = New-Object Windows.Forms.Panel
$pHor.Location = New-Object Drawing.Point(20, 256); $pHor.Size = New-Object Drawing.Size(500, 196); $pHor.BackColor = $painel; $pHor.Visible = $false
$p4.Controls.Add($pHor)
$script:pai = $pHor
$chkHor = New-Object Windows.Forms.CheckBox
$chkHor.Text = 'Quero um horario para hibernar e religar sozinho'
$chkHor.Location = New-Object Drawing.Point(14, 10); $chkHor.Size = New-Object Drawing.Size(470, 24)
$chkHor.Font = New-Object Drawing.Font('Segoe UI', 10, [Drawing.FontStyle]::Bold); $chkHor.ForeColor = $claro; $chkHor.BackColor = [Drawing.Color]::Transparent
$pHor.Controls.Add($chkHor)
[void](Rotulo 'Hibernar as (HH:MM)' 14 42 150 18 8.5 $suave $true)
[void](Rotulo 'Solicitar despertar (HH:MM)' 190 42 200 18 8.5 $suave $true)
$tHib = Caixa '23:00' 14 62 120
$tAco = Caixa '07:00' 190 62 120
[void](Rotulo 'Se deixar a caixa de cima DESMARCADA, nada e agendado: a hibernacao so fica disponivel. Despertar depende da tomada, dos temporizadores do Windows e do suporte do PC. O Wattcha nao confirma um despertar real.' 14 98 472 44 8.5 $suave $false)
$bSalvaHor = Botao 'SALVAR' 14 148 230 38 $amarelo $escuro 10.5
$bTiraHor = Botao 'REMOVER HORARIOS' 254 148 232 38 $painel $claro 10
$script:pai = $p4
$lHorarios = Rotulo '' 20 460 500 66 9 $suave $false

$bHibSim.Add_Click({
    if (-not (ExigeAdmin)) { return }
    $saida = (& powercfg /h on 2>&1) -join ' '
    AtualizarHib
    if (HibLigada) {
        $lHibRes.ForeColor = $verde
        $lHibRes.Text = 'Hibernacao LIGADA. Quer um horario? Marque abaixo. Se nao quiser, pode parar por aqui.'
        $pHor.Visible = $true
    } else {
        $lHibRes.ForeColor = $amarelo
        $lHibRes.Text = 'Nao consegui ligar: ' + $saida
    }
})
$bHibNao.Add_Click({
    if (-not (ExigeAdmin)) { return }
    try { RemoverTarefas } catch { $lHibRes.Text = 'Nao confirmei a remocao dos horarios: ' + $_.Exception.Message; AtualizarHib; return }
    $saida = (& powercfg /h off 2>&1) -join ' '
    AtualizarHib
    $pHor.Visible = $false
    if (-not (HibLigada)) {
        $lHibRes.ForeColor = $verde
        $lHibRes.Text = 'Hibernacao DESLIGADA e arquivo hiberfil.sys apagado. Espaco liberado no disco.'
    } else {
        $lHibRes.ForeColor = $amarelo
        $lHibRes.Text = 'Nao consegui desligar: ' + $saida
    }
})

$bSalvaHor.Add_Click({
    if (-not (ExigeAdmin)) { return }
    if (-not $chkHor.Checked) { $lHibRes.Text = 'Nenhum horario marcado. Nada mudou.'; return }
    if (-not (HibLigada)) { $lHibRes.Text = 'Ligue a hibernacao no botao acima antes de criar horarios.'; return }
    $h1 = HoraValida $tHib.Text; $h2 = HoraValida $tAco.Text
    if (-not $h1 -or -not $h2 -or $h1 -eq $h2) { $lHibRes.ForeColor = $amarelo; $lHibRes.Text = 'Use dois horarios diferentes no formato HH:MM.'; return }
    try {
        $u = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $a1 = New-ScheduledTaskAction -Execute 'shutdown.exe' -Argument '/h' -ErrorAction Stop
        $a2 = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument '/c exit' -ErrorAction Stop
        $specs = @{
            'Wattcha-Hibernar' = @{ At = $h1; Action = $a1; Wake = $false }
            'Wattcha-Acordar' = @{ At = $h2; Action = $a2; Wake = $true }
        }
        foreach ($item in $specs.Values) {
            $item.Trigger = New-ScheduledTaskTrigger -Daily -At $item.At -ErrorAction Stop
            $item.Settings = if ($item.Wake) { New-ScheduledTaskSettingsSet -WakeToRun -ErrorAction Stop } else { New-ScheduledTaskSettingsSet -ErrorAction Stop }
        }
        $backs = {
            param($name)
            if (BuscarTarefaWattcha $name) { Export-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop }
        }
        $writer = {
            param($name)
            $item = $specs[$name]
            Register-ScheduledTask -TaskName $name -TaskPath '\' -Action $item.Action -Trigger $item.Trigger -Settings $item.Settings -User $u -Force -ErrorAction Stop
        }
        $check = {
            param($name)
            $task = BuscarTarefaWattcha $name
            $item = $specs[$name]
            if (-not $task -or @($task.Actions).Count -ne 1 -or @($task.Triggers).Count -ne 1) { return $false }
            $time = [datetime]::Parse($task.Triggers[0].StartBoundary).ToString('HH:mm')
            return ($task.Actions[0].Execute -eq $item.Action.Execute -and $task.Actions[0].Arguments -eq $item.Action.Arguments -and
                $time -eq $item.At -and [bool]$task.Settings.WakeToRun -eq $item.Wake -and $task.State -ne 'Disabled')
        }
        Update-WattchaSchedulePair $script:TarefasHib $backs $writer $check {
            param($name,$xml) Register-ScheduledTask -TaskName $name -TaskPath '\' -Xml $xml -Force -ErrorAction Stop
        } { param($name) RemoverTarefaWattcha $name }
        # Do not silently alter the user's global wake-timer policy.
        $lHibRes.ForeColor = $verde
        $lHibRes.Text = 'Tarefas registradas: ' + $h1 + ' / ' + $h2 + '. Acordar depende de energia, temporizadores e suporte do PC; nao foi testado.'
    } catch {
        $lHibRes.ForeColor = $amarelo
        $lHibRes.Text = 'Nao confirmei a agenda: ' + $_.Exception.Message
    }
    AtualizarHib
})
$bTiraHor.Add_Click({
    if (-not (ExigeAdmin)) { return }
    try { RemoverTarefas; $lHibRes.ForeColor = $verde; $lHibRes.Text = 'Horarios removidos.' }
    catch { $lHibRes.ForeColor = $amarelo; $lHibRes.Text = 'Nao confirmei a remocao completa: ' + $_.Exception.Message }
    AtualizarHib
})

AtualizarHib
if (HibLigada) { $pHor.Visible = $true }

# =====================================================================
#  ABA 5 - AJUSTES
# =====================================================================
$p5 = $paginas[4]
$script:pai = $p5
$script:sair = $false
$script:avisouBandeja = $false
$nomeTarefaAuto = 'Wattcha-Iniciar'
$chaveRun = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$nomeRun = 'Wattcha'

function AutoLigado {
    $t = Get-ScheduledTask -TaskName $script:nomeTarefaAuto -ErrorAction SilentlyContinue
    if ($t) { return $true }
    $v = (Get-ItemProperty -Path $script:chaveRun -Name $script:nomeRun -ErrorAction SilentlyContinue).($script:nomeRun)
    return [bool]$v
}
function AutoDesligar {
    Unregister-ScheduledTask -TaskName $script:nomeTarefaAuto -Confirm:$false -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path $script:chaveRun -Name $script:nomeRun -ErrorAction SilentlyContinue
}
function AutoLigar {
    $vbs = Join-Path (Split-Path -Parent $PSCommandPath) 'Abrir-Wattcha.vbs'
    if (Test-Path $vbs) { $exe = 'wscript.exe'; $arg = '//B "' + $vbs + '" -Segundo' }
    else { $exe = 'powershell.exe'; $arg = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $PSCommandPath + '" -Segundo' }
    if ($script:souAdmin) {
        $u = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $a = New-ScheduledTaskAction -Execute $exe -Argument $arg
        $t = New-ScheduledTaskTrigger -AtLogOn -User $u
        $pr = New-ScheduledTaskPrincipal -UserId $u -LogonType Interactive -RunLevel Highest
        $st = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero)
        Register-ScheduledTask -TaskName $script:nomeTarefaAuto -Action $a -Trigger $t -Principal $pr -Settings $st -Force -ErrorAction Stop | Out-Null
        Remove-ItemProperty -Path $script:chaveRun -Name $script:nomeRun -ErrorAction SilentlyContinue
        return 'admin'
    }
    if (-not (Test-Path $script:chaveRun)) { New-Item -Path $script:chaveRun -Force | Out-Null }
    Set-ItemProperty -Path $script:chaveRun -Name $script:nomeRun -Value ($exe + ' ' + $arg)
    return 'normal'
}

[void](Rotulo 'AJUSTES' 20 0 500 24 11 $claro $true)

$c1 = New-Object Windows.Forms.Panel
$c1.Location = New-Object Drawing.Point(20, 32); $c1.Size = New-Object Drawing.Size(500, 130); $c1.BackColor = $painel
$p5.Controls.Add($c1)
$script:pai = $c1
$chkAuto = New-Object Windows.Forms.CheckBox
$chkAuto.Text = 'Abrir junto com o Windows (e medir sozinho)'
$chkAuto.Location = New-Object Drawing.Point(14, 10); $chkAuto.Size = New-Object Drawing.Size(472, 26)
$chkAuto.Font = New-Object Drawing.Font('Segoe UI', 10.5, [Drawing.FontStyle]::Bold); $chkAuto.ForeColor = $claro; $chkAuto.BackColor = [Drawing.Color]::Transparent
$c1.Controls.Add($chkAuto)
[void](Rotulo 'Quando o computador ligar, o programa abre sozinho, escondido perto do relogio, e ja comeca a medir. Assim o HISTORICO fica completo, dia apos dia, sem voce precisar fazer nada. Se mover a pasta do programa, ligue esta opcao de novo.' 14 42 472 62 8.5 $suave $false)
$lAutoRes = Rotulo '' 14 104 472 20 8.5 $verde $true

$c2 = New-Object Windows.Forms.Panel
$c2.Location = New-Object Drawing.Point(20, 172); $c2.Size = New-Object Drawing.Size(500, 118); $c2.BackColor = $painel
$p5.Controls.Add($c2)
$script:pai = $c2
$chkBand = New-Object Windows.Forms.CheckBox
$chkBand.Text = 'Ao fechar ou minimizar, continuar rodando'
$chkBand.Location = New-Object Drawing.Point(14, 10); $chkBand.Size = New-Object Drawing.Size(472, 26)
$chkBand.Font = New-Object Drawing.Font('Segoe UI', 10.5, [Drawing.FontStyle]::Bold); $chkBand.ForeColor = $claro; $chkBand.BackColor = [Drawing.Color]::Transparent
$chkBand.Checked = [bool]$cfg.Bandeja
$c2.Controls.Add($chkBand)
[void](Rotulo 'O programa nao fecha: ele vai para o cantinho da barra de tarefas (perto do relogio, icone amarelo com raio) e segue medindo. Clique duas vezes no icone para abrir. Para sair de verdade: botao direito no icone > Sair de vez.' 14 42 472 70 8.5 $suave $false)

$script:pai = $p5
$lAjusteRes = Rotulo '' 20 300 500 22 9.5 $verde $true
[void](Rotulo ('Seus dados (historico e ajustes) ficam guardados so neste computador, na pasta: ' + $pastaDados) 20 328 500 36 8 $suave $false)

$chkAuto.Checked = (AutoLigado)
$chkAuto.Add_Click({
    if ($chkAuto.Checked) {
        try {
            $modo = AutoLigar
            if ($modo -eq 'admin') { $lAutoRes.Text = 'Ligado: abre com o Windows ja como administrador.' }
            else { $lAutoRes.Text = 'Ligado. (Para abrir ja como administrador, ligue esta opcao com o programa aberto como administrador.)' }
            $lAutoRes.ForeColor = $verde
        } catch {
            $chkAuto.Checked = $false
            $lAutoRes.ForeColor = $amarelo
            $lAutoRes.Text = 'Nao consegui ligar: ' + $_.Exception.Message
        }
    } else {
        AutoDesligar
        $lAutoRes.ForeColor = $verde
        $lAutoRes.Text = 'Desligado: o programa nao abre mais com o Windows.'
    }
})
$chkBand.Add_Click({
    $script:cfg.Bandeja = [bool]$chkBand.Checked
    SalvarCfg
    if ($chkBand.Checked) { $lAjusteRes.Text = 'Ao fechar, o programa continua rodando perto do relogio.' }
    else { $lAjusteRes.Text = 'Ao fechar, o programa fecha de verdade.' }
})

# ---- atualizacoes ----
$script:pai = $p5
$c3 = New-Object Windows.Forms.Panel
$c3.Location = New-Object Drawing.Point(20, 372); $c3.Size = New-Object Drawing.Size(500, 124); $c3.BackColor = $painel
$p5.Controls.Add($c3)
$script:pai = $c3
$chkAtu = New-Object Windows.Forms.CheckBox
$chkAtu.Text = 'Instalar atualizacoes sozinho (recomendado)'
$chkAtu.Location = New-Object Drawing.Point(14, 10); $chkAtu.Size = New-Object Drawing.Size(472, 26)
$chkAtu.Font = New-Object Drawing.Font('Segoe UI', 10.5, [Drawing.FontStyle]::Bold); $chkAtu.ForeColor = $claro; $chkAtu.BackColor = [Drawing.Color]::Transparent
$chkAtu.Checked = [bool]$cfg.AutoAtualizar
$c3.Controls.Add($chkAtu)
[void](Rotulo ('Versao instalada: ' + $VersaoApp + '. O programa confere sozinho, uma vez por dia, se saiu versao nova.') 14 40 472 20 8.5 $suave $false)
$bAtu = Botao 'VERIFICAR AGORA' 14 70 190 34 $amarelo $escuro 9
$lAtuRes = Rotulo '' 214 68 276 48 8.5 $verde $true
$chkAtu.Add_Click({ $script:cfg.AutoAtualizar = [bool]$chkAtu.Checked; SalvarCfg })
$script:pai = $p5

$script:atuEstado = 'ocioso'
$script:tarefaAtu = $null; $script:wcAtu = $null; $script:atuInicio = $null; $script:atuInfo = $null; $script:atuManual = $false
$script:basesBaixa = @($UrlsBase); $script:idxBaixa = 0

function NovoWebClient {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $w = New-Object Net.WebClient
    $w.Headers.Add('Cache-Control', 'no-cache')
    $w.Headers.Add('User-Agent', 'Wattcha/' + $script:VersaoApp)
    return $w
}
function FimAtu($msg, $cor) {
    $script:atuEstado = 'ocioso'
    if ($script:atuManual) {
        $script:lAtuRes.Text = $msg
        if ($cor -eq 'aviso') { $script:lAtuRes.ForeColor = $script:amarelo } else { $script:lAtuRes.ForeColor = $script:verde }
    }
}
# anota em %LOCALAPPDATA%\Wattcha\atualizacao.log o que aconteceu com as atualizacoes (para entender problemas depois)
function RegistrarAtu($msg) {
    try {
        $arq = Join-Path $script:pastaDados 'atualizacao.log'
        if ((Test-Path $arq) -and (Get-Item $arq).Length -gt 200KB) { Move-Item -Path $arq -Destination ($arq + '.antigo') -Force }
        Add-Content -Path $arq -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + '  v' + $script:VersaoApp + '  ' + $msg) -Encoding UTF8
    } catch {}
}
# confere a assinatura RSA-SHA256 (PKCS#1 v1.5) dos bytes do arquivo com a chave publica embutida
function AssinaturaValida($bytes, $assinaturaB64) {
    if (-not $bytes -or [string]::IsNullOrWhiteSpace('' + $assinaturaB64)) { return $false }
    $rsa = $null
    try {
        $assin = [Convert]::FromBase64String(('' + $assinaturaB64).Trim())
        $rsa = New-Object Security.Cryptography.RSACryptoServiceProvider
        $rsa.FromXmlString($script:ChavePublicaAtu)
        return [bool]$rsa.VerifyData([byte[]]$bytes, $assin, [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
    } catch { return $false }
    finally { if ($rsa) { $rsa.Dispose() } }
}
# devolve '' se o arquivo baixado pode ser instalado, ou o motivo de recusar
function ConferirAtualizacao($bytes, $info) {
    if (-not $bytes -or $bytes.Length -lt 100) { return 'arquivo baixado vazio' }
    $sha = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash([byte[]]$bytes)).Replace('-', '').ToLower()
    if ($sha -ne ('' + $info.sha256).ToLower()) { return 'sha256 diferente do versao.json' }
    if ([string]::IsNullOrWhiteSpace('' + $info.assinatura)) { return 'versao.json sem assinatura' }
    if (-not (AssinaturaValida $bytes $info.assinatura)) { return 'assinatura invalida para a chave do programa' }
    $texto = [Text.Encoding]::UTF8.GetString([byte[]]$bytes).TrimStart([char]0xFEFF)
    $tk = $null; $er = $null
    [void][Management.Automation.Language.Parser]::ParseInput($texto, [ref]$tk, [ref]$er)
    if ($er.Count -gt 0) { return 'arquivo com erro de sintaxe' }
    $padrao = '\$VersaoApp = ''' + [regex]::Escape('' + $info.versao) + ''''
    if ($texto -notmatch $padrao) { return 'versao dentro do arquivo nao bate com o versao.json' }
    return ''
}
function PedirVersao {
    $script:wcAtu = NovoWebClient
    $script:tarefaAtu = $script:wcAtu.DownloadStringTaskAsync([Uri]($script:UrlsBase[$script:idxBase] + 'versao.json?t=' + [DateTime]::UtcNow.Ticks))
    $script:atuInicio = Get-Date
}
function PedirArquivo {
    $script:wcAtu = NovoWebClient
    $script:tarefaAtu = $script:wcAtu.DownloadDataTaskAsync([Uri]($script:basesBaixa[$script:idxBaixa] + 'Wattcha.ps1?t=' + [DateTime]::UtcNow.Ticks))
    $script:atuInicio = Get-Date
}
# passa para o proximo endereco da lista; devolve $false se ja tentou todos
function TentarProximoEndereco {
    for ($i = 0; $i -lt 5; $i++) {
        try {
            if ($script:atuEstado -eq 'verificando') {
                if ($script:idxBase -ge ($script:UrlsBase.Count - 1)) { return $false }
                $script:idxBase++; PedirVersao; return $true
            }
            if ($script:atuEstado -eq 'baixando') {
                if ($script:idxBaixa -ge ($script:basesBaixa.Count - 1)) { return $false }
                $script:idxBaixa++; PedirArquivo; return $true
            }
            return $false
        } catch { RegistrarAtu ('erro ao pedir o proximo endereco: ' + $_.Exception.Message) }
    }
    return $false
}
function ChecarAtualizacao($manual) {
    if ($script:atuEstado -ne 'ocioso') { return }
    $script:atuManual = [bool]$manual
    $script:atuEstado = 'verificando'; $script:atuInicio = Get-Date
    $script:idxBase = 0; $script:baseOk = $null
    if ($manual) { $script:lAtuRes.ForeColor = $script:suave; $script:lAtuRes.Text = 'Verificando...' }
    try { PedirVersao }
    catch { if (-not (TentarProximoEndereco)) { FimAtu 'Sem internet agora.' 'aviso' } }
}
function BaixarAtualizacao {
    if ($script:atuEstado -ne 'ocioso' -or -not $script:atuInfo) { return }
    $script:atuEstado = 'baixando'; $script:atuInicio = Get-Date
    $script:atuManual = $true
    $script:lAtuRes.ForeColor = $script:suave; $script:lAtuRes.Text = 'Baixando a versao ' + $script:atuInfo.versao + '...'
    # primeiro o endereco que respondeu o versao.json, depois os outros
    $script:basesBaixa = @($script:baseOk) + @($script:UrlsBase | Where-Object { $_ -ne $script:baseOk })
    $script:idxBaixa = 0
    try { PedirArquivo }
    catch { if (-not (TentarProximoEndereco)) { FimAtu 'Nao consegui baixar. Tente de novo mais tarde.' 'aviso' } }
}
function Reiniciar {
    $linha = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $PSCommandPath + '" -AguardarFechar'
    if (-not $script:f.Visible) { $linha += ' -Segundo' } elseif ($script:rodando) { $linha += ' -Medir' }
    try {
        if ($script:souAdmin) { Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $linha -ErrorAction Stop }
        else { Start-Process -FilePath 'powershell.exe' -ArgumentList $linha -WindowStyle Hidden -ErrorAction Stop }
    } catch { return }
    $script:sair = $true
    $script:f.Close()
}
function AplicarAtualizacao($bytes) {
    $info = $script:atuInfo
    try {
        $motivo = ConferirAtualizacao $bytes $info
        if ($motivo) {
            RegistrarAtu ('versao ' + $info.versao + ' RECUSADA: ' + $motivo + ' (baixada de ' + $script:basesBaixa[$script:idxBaixa] + ')')
            FimAtu ('A atualizacao nao passou na conferencia de seguranca (' + $motivo + '). Nada foi trocado.') 'aviso'
            return
        }
        $dest = $PSCommandPath
        $metadata = $info
        Write-WattchaAtomicBytes -Path $dest -Bytes $bytes -KeepBackup -Validate {
            param([byte[]]$staged)
            $recusa = ConferirAtualizacao $staged $metadata
            if ($recusa) { throw ('verificacao do arquivo temporario: ' + $recusa) }
        }
    } catch { RegistrarAtu ('erro ao instalar: ' + $_.Exception.Message); FimAtu ('Nao consegui instalar a atualizacao: ' + $_.Exception.Message) 'aviso'; return }
    RegistrarAtu ('atualizado para a versao ' + $info.versao + ' (assinatura conferida)')
    $script:atuEstado = 'ocioso'; $script:atuInfo = $null
    $script:bAtu.Text = 'VERIFICAR AGORA'
    $script:abaBtn[4].Text = 'AJUSTES'
    $script:lAtuRes.ForeColor = $script:verde
    $script:lAtuRes.Text = 'Atualizado para a versao ' + $info.versao + '. Copia anterior preservada em Wattcha.ps1.bak.'
    if (-not $script:f.Visible) { if (-not $script:souAdmin) { Reiniciar } }
    else {
        $r = [Windows.Forms.MessageBox]::Show('O Wattcha foi atualizado para a versao ' + $info.versao + '. Reiniciar agora para usar?', 'Wattcha', 'YesNo', 'Question')
        if ($r -eq 'Yes') { Reiniciar }
    }
}
$tAtu = New-Object Windows.Forms.Timer
$tAtu.Interval = 700
$tAtu.Add_Tick({
    if ($script:atuEstado -eq 'ocioso') { return }
    $t = $script:tarefaAtu
    if (-not $t) { $script:atuEstado = 'ocioso'; return }
    $ondeAgora = $script:UrlsBase[$script:idxBase]
    if ($script:atuEstado -eq 'baixando') { $ondeAgora = $script:basesBaixa[$script:idxBaixa] }
    if (-not $t.IsCompleted -and ((Get-Date) - $script:atuInicio).TotalSeconds -gt $script:SegundosPorEndereco) {
        # esse endereco demorou demais: larga ele e tenta o proximo antes de desistir
        try { $script:wcAtu.CancelAsync() } catch {}
        RegistrarAtu ($script:atuEstado + ': sem resposta em ' + $script:SegundosPorEndereco + ' s de ' + $ondeAgora)
        if (TentarProximoEndereco) { return }
        FimAtu 'O servidor nao respondeu. Tente de novo mais tarde.' 'aviso'
        return
    }
    if (-not $t.IsCompleted) { return }
    if ($t.IsFaulted -or $t.IsCanceled) {
        $erro = 'cancelado'; try { $erro = $t.Exception.GetBaseException().Message } catch {}
        RegistrarAtu ($script:atuEstado + ': falhou em ' + $ondeAgora + ' - ' + $erro)
        if (TentarProximoEndereco) { return }
        if ($script:atuEstado -eq 'baixando') { FimAtu 'Nao consegui baixar. Tente de novo mais tarde.' 'aviso' }
        else { FimAtu 'Nao consegui verificar agora (sem internet?).' 'aviso' }
        return
    }
    if ($script:atuEstado -eq 'verificando') {
        try {
            $info = $t.Result | ConvertFrom-Json
            $nova = [version]('' + $info.versao); $atual = [version]$script:VersaoApp
        } catch {
            RegistrarAtu ('versao.json ilegivel em ' + $ondeAgora)
            if (TentarProximoEndereco) { return }
            FimAtu 'Resposta do servidor ilegivel. Tente mais tarde.' 'aviso'; return
        }
        $script:baseOk = $script:UrlsBase[$script:idxBase]
        $script:cfg.UltimaChecagem = (Get-Date).ToString('o'); SalvarCfg
        if ($nova -gt $atual) {
            $script:atuInfo = $info
            $script:atuEstado = 'ocioso'
            $script:bAtu.Text = 'ATUALIZAR PARA ' + $info.versao
            $script:abaBtn[4].Text = 'AJUSTES *'
            $script:lAtuRes.ForeColor = $script:amarelo
            $script:lAtuRes.Text = 'Versao nova: ' + $info.versao + '. ' + $info.notas
            if ([bool]$script:cfg.AutoAtualizar) { BaixarAtualizacao }
            elseif (-not $script:f.Visible) { try { $script:ni.ShowBalloonTip(4000, 'Wattcha', 'Tem versao nova. Abra o Wattcha > AJUSTES para atualizar.', [Windows.Forms.ToolTipIcon]::Info) } catch {} }
        } else {
            FimAtu ('Voce ja usa a versao mais nova (' + $script:VersaoApp + ').') 'ok'
        }
    } elseif ($script:atuEstado -eq 'baixando') {
        AplicarAtualizacao $t.Result
    }
})
$tAtu.Start()
$bAtu.Add_Click({
    if ($script:atuInfo) { $script:atuManual = $true; BaixarAtualizacao } else { ChecarAtualizacao $true }
})
function ChecagemAutomatica {
    $ult = [datetime]::MinValue
    try { $ult = [datetime]::Parse('' + $script:cfg.UltimaChecagem, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) } catch {}
    if (((Get-Date) - $ult).TotalHours -ge 20) { ChecarAtualizacao $false }
}
$tIni = New-Object Windows.Forms.Timer
$tIni.Interval = 12000
$tIni.Add_Tick({ $script:tIni.Stop(); ChecagemAutomatica })
$tIni.Start()
$tDia = New-Object Windows.Forms.Timer
$tDia.Interval = 3600000
$tDia.Add_Tick({ ChecagemAutomatica })
$tDia.Start()

# ---------------- Historico (por dia) ----------------
$script:hist = @{}

function Read-WattchaHistory([string]$Path) {
    $history = @{}; $invalid = 0
    if (-not (Test-Path -LiteralPath $Path)) { return [pscustomobject]@{ Data = $history; Issues = $invalid } }
    $lines = @(Get-Content -LiteralPath $Path -ErrorAction Stop)
    $header = '^\s*"?Data"?\s*,\s*"?Seg"?\s*,\s*"?Kwh"?\s*,\s*"?Custo"?\s*$'
    if ($lines.Count -eq 0 -or $lines[0] -notmatch $header) { return [pscustomobject]@{ Data = $history; Issues = 1 } }
    foreach ($line in ($lines | Select-Object -Skip 1)) {
        $m = [regex]::Match($line, '^\s*"?(\d{4}-\d{2}-\d{2})"?\s*,\s*"?(\d+(?:\.\d+)?)"?\s*,\s*"?(\d+(?:\.\d+)?)"?\s*,\s*"?(\d+(?:\.\d+)?)"?\s*$')
        if (-not $m.Success) { $invalid++; continue }
        try {
            $culture = [Globalization.CultureInfo]::InvariantCulture
            [void][datetime]::ParseExact($m.Groups[1].Value, 'yyyy-MM-dd', $culture)
            $seg = [double]::Parse($m.Groups[2].Value, $culture); $kWh = [double]::Parse($m.Groups[3].Value, $culture)
            $cost = [double]::Parse($m.Groups[4].Value, $culture)
            if ($seg -gt 90000 -or [double]::IsInfinity($kWh) -or [double]::IsInfinity($cost)) { throw 'linha invalida' }
            $key = $m.Groups[1].Value
            $history[$key] = [pscustomobject]@{ Data = $key; Seg = $seg; Kwh = $kWh; Custo = $cost }
        } catch { $invalid++ }
    }
    return [pscustomobject]@{ Data = $history; Issues = $invalid }
}
function CarregarHist {
    $script:hist = @{}; $script:histInvalid = $false
    try {
        $primary = Read-WattchaHistory $script:arqHist
        $script:hist = $primary.Data
        if ($primary.Issues -or -not (Test-Path -LiteralPath $script:arqHist)) {
            $script:histInvalid = $true
            $back = Read-WattchaHistory ($script:arqHist + '.bak')
            foreach ($day in $back.Data.Keys) { if (-not $script:hist.ContainsKey($day)) { $script:hist[$day] = $back.Data[$day] } }
            if ($primary.Issues) { AvisarFalhaDados ('Historico: ' + $primary.Issues + ' linha(s) invalida(s); demais dados preservados.') }
        }
    } catch {
        $script:histInvalid = $true
        $script:noSaveHistory = $true
        AvisarFalhaDados 'Historico ilegivel. A copia existente nao sera sobrescrita nesta sessao.'
    }
}
function SalvarHist {
    if ($script:noSaveHistory) { return }
    try {
        $rows = @(foreach ($k in ($script:hist.Keys | Sort-Object)) {
            $r = $script:hist[$k]
            [pscustomobject]@{ Data = $r.Data; Seg = $r.Seg.ToString('0.##', $script:inv); Kwh = $r.Kwh.ToString('0.########', $script:inv); Custo = $r.Custo.ToString('0.########', $script:inv) }
        })
        if ($rows.Count) {
            $contents = ($rows | ConvertTo-Csv -NoTypeInformation) -join [Environment]::NewLine
            Write-WattchaAtomicText $script:arqHist $contents -PreserveBackup:$script:histInvalid
            $script:histInvalid = $false
        }
    } catch { AvisarFalhaDados 'Nao consegui salvar o historico; nenhum arquivo valido foi apagado.' }
}

function AtualizarHistorico {
    $script:lv.BeginUpdate()
    $script:lv.Items.Clear()
    $totK = 0.0; $totC = 0.0; $nDias = 0
    $hojeTxt = (Get-Date).ToString('yyyy-MM-dd')
    foreach ($k in ($script:hist.Keys | Sort-Object -Descending)) {
        $r = $script:hist[$k]
        if ($r.Seg -le 0) { continue }
        $d = [datetime]::ParseExact($r.Data, 'yyyy-MM-dd', $script:inv)
        $etq = $d.ToString('dd/MM/yyyy')
        if ($r.Data -eq $hojeTxt) { $etq = $etq + ' (hoje)' }
        if ($r.Seg -lt 23.9 * 3600) { $etq += ' [parcial]' }
        $hh = [int][math]::Floor($r.Seg / 3600.0)
        $mm = [int][math]::Floor(($r.Seg % 3600.0) / 60.0)
        $mediaW = $r.Kwh * 1000.0 / ($r.Seg / 3600.0)
        $it = New-Object Windows.Forms.ListViewItem($etq)
        [void]$it.SubItems.Add(('{0:00}h{1:00}min' -f $hh, $mm))
        [void]$it.SubItems.Add(('{0:N2} kWh' -f $r.Kwh))
        [void]$it.SubItems.Add(('{0:N0} W' -f $mediaW))
        [void]$it.SubItems.Add((Reais $r.Custo))
        [void]$script:lv.Items.Add($it)
        $totK += $r.Kwh; $totC += $r.Custo; $nDias++
    }
    $script:lv.EndUpdate()
    if ($nDias -eq 0) {
        $script:lHistMedia.Text = 'sem dados ainda'
        $script:lHistTotal.Text = 'Clique em INICIAR na tela AO VIVO para comecar a registrar.'
    } else {
        $script:lHistMedia.Text = ('{0:N2} kWh  =  {1} por dia' -f ($totK / $nDias), (Reais ($totC / $nDias)))
        $script:lHistTotal.Text = ('Dias com registro (inclusive parciais): {0}   |   Total: {1:N2} kWh  =  {2}' -f $nDias, $totK, (Reais $totC))
    }
}
$bApagaHist.Add_Click({
    $r = [Windows.Forms.MessageBox]::Show('Apagar TODO o historico de consumo? Isso nao pode ser desfeito.', 'Apagar historico', 'YesNo', 'Warning')
    if ($r -eq 'Yes') {
        try {
            foreach ($file in @($script:arqHist, ($script:arqHist + '.bak'))) {
                if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -ErrorAction Stop }
            }
            $script:hist = @{}; $script:noSaveHistory = $false; AtualizarHistorico
        } catch { AvisarFalhaDados 'Nao confirmei a remocao completa do historico.' }
    }
})
CarregarHist

# ---------------- Logica do medidor ----------------
$script:rodando = $false

$script:segundos = 0.0; $script:n = 0; $script:min = 99999.0; $script:max = 0.0
$script:kwh = 0.0; $script:custoAc = 0.0; $script:inicio = $null; $script:ultimo = $null; $script:custoMes = 0.0; $script:mediaW = 0.0
$script:contaTick = 0
$script:sampleJob = $null; $script:lastReading = $null
function Get-WattchaIntervals([datetimeoffset]$Start, [datetimeoffset]$End, [double]$Watts, [double]$Rate,
                              [TimeZoneInfo]$Zone = [TimeZoneInfo]::Local, [int]$MaxGap = 30) {
    if ($End -le $Start -or ($End - $Start).TotalSeconds -gt $MaxGap) { return }
    if ($Watts -lt 0 -or $Rate -lt 0 -or [double]::IsNaN($Watts) -or [double]::IsInfinity($Watts) -or
        [double]::IsNaN($Rate) -or [double]::IsInfinity($Rate)) { return }
    $p = $Start
    while ($p -lt $End) {
        $local = [TimeZoneInfo]::ConvertTime($p, $Zone)
        $mid = [datetime]::SpecifyKind($local.Date.AddDays(1), [DateTimeKind]::Unspecified)
        while ($Zone.IsInvalidTime($mid)) { $mid = $mid.AddMinutes(1) }
        $offset = $Zone.GetUtcOffset($mid)
        if ($Zone.IsAmbiguousTime($mid)) { $offset = ($Zone.GetAmbiguousTimeOffsets($mid) | Sort-Object -Descending | Select-Object -First 1) }
        $boundary = [datetimeoffset]::new($mid, $offset)
        $next = if ($boundary -gt $p -and $boundary -lt $End) { $boundary } else { $End }
        $sec = ($next - $p).TotalSeconds; $kw = $Watts * $sec / 3600000.0
        [pscustomobject]@{ Data = $local.ToString('yyyy-MM-dd'); Seg = $sec; Kwh = $kw; Custo = $kw * $Rate }
        $p = $next
    }
}
function Start-WattchaSample($Hardware, $Monitor, $Calibration, [string]$Worker) {
    $engine = [PowerShell]::Create()
    try {
        [void]$engine.AddScript($Worker).AddArgument($Hardware).AddArgument($Monitor).AddArgument($Calibration)
        $clock = [Diagnostics.Stopwatch]::StartNew()
        return @{ Engine = $engine; Pending = $engine.BeginInvoke(); Clock = $clock; Cancel = $null; Stale = $false }
    } catch { $engine.Dispose(); throw }
}
function Get-WattchaSampleResult($Job, [long]$DeadlineMs = 4500) {
    if ($Job.Stale) {
        if ($Job.Cancel -and -not $Job.Cancel.IsCompleted) { return @{ Status = 'stopping' } }
        if (-not $Job.Pending.IsCompleted) { return @{ Status = 'stopping' } }
        try { if ($Job.Cancel) { $Job.Engine.EndStop($Job.Cancel) } } catch {}
        try { $null = $Job.Engine.EndInvoke($Job.Pending) } catch {}
        $Job.Engine.Dispose()
        return @{ Status = 'discarded' }
    }
    if ($Job.Clock.ElapsedMilliseconds -gt $DeadlineMs) {
        $Job.Stale = $true
        try { $Job.Cancel = $Job.Engine.BeginStop($null, $null) } catch {}
        return @{ Status = 'timeout' }
    }
    if (-not $Job.Pending.IsCompleted) { return @{ Status = 'pending' } }
    try {
        $out = @($Job.Engine.EndInvoke($Job.Pending))
        if ($out.Count -ne 1 -or $null -eq $out[0].PSObject.Properties['Parede']) { return @{ Status = 'error' } }
        return @{ Status = 'ready'; Value = $out[0] }
    } catch { return @{ Status = 'error' } }
    finally { $Job.Engine.Dispose() }
}
$script:sampleWorker = 'param($hardware,$monitor,$calibration); foreach ($entry in $hardware.GetEnumerator()) { Set-Variable -Scope Script -Name $entry.Key -Value $entry.Value }'
foreach ($name in @('Read-WattchaNvidia','Get-WattchaGpuPower','Medir')) {
    $script:sampleWorker += [Environment]::NewLine + 'function ' + $name + ' { ' + (Get-Command $name).ScriptBlock.ToString() + ' }'
}
$script:sampleWorker += [Environment]::NewLine + 'Medir $monitor $calibration'
$script:hardwareSample = @{
    cpuOcioso = $cpuOcioso; tdp = $tdp; smi = $smi; gpuOciosa = $gpuOciosa; gpuMax = $gpuMax
    ramW = $ramW; discosW = $discosW; baseW = $baseW; eficiencia = $eficiencia
}
$timer = New-Object Windows.Forms.Timer
$timer.Interval = 250
$script:samplePeriod = 2000
$script:nextSample = [datetimeoffset]::MinValue
function AplicarLeituraWattcha($m, $tarifa, $horas) {
    $agora = [datetimeoffset]$m.At
    if ($script:ultimo -and $script:lastReading) {
        $segments = @(Get-WattchaIntervals $script:ultimo $agora $script:lastReading.Parede $script:lastReading.Rate)
        foreach ($seg in $segments) {
            $script:kwh += $seg.Kwh; $script:segundos += $seg.Seg; $script:custoAc += $seg.Custo
            if (-not $script:hist.ContainsKey($seg.Data)) {
                $script:hist[$seg.Data] = [pscustomobject]@{ Data = $seg.Data; Seg = 0.0; Kwh = 0.0; Custo = 0.0 }
            }
            $rh = $script:hist[$seg.Data]
            $rh.Seg += $seg.Seg; $rh.Kwh += $seg.Kwh; $rh.Custo += $seg.Custo
        }
    }
    $m | Add-Member -NotePropertyName Rate -NotePropertyValue $tarifa -Force
    $script:lastReading = $m; $script:ultimo = $agora
    $script:n++; $script:min = [math]::Min($script:min, $m.Parede); $script:max = [math]::Max($script:max, $m.Parede)
    $media = if ($script:segundos -gt 0) { $script:kwh * 3600000.0 / $script:segundos } else { $m.Parede }
    $script:mediaW = $media; $script:contaTick++
    if ($script:contaTick % 15 -eq 0) { SalvarHist; SalvarCfg }
    $kwhMes = $media / 1000.0 * $horas * 30
    $script:custoMes = $kwhMes * $tarifa
    $lMes.Text = Reais $script:custoMes; $lKwhMes.Text = ('{0:N1} kWh estimados/mes' -f $kwhMes)
    $lAgora.Text = ('~{0:N0} W' -f $m.Parede); $lMedia.Text = ('~{0:N0} W' -f $media)
    $lDia.Text = Reais ($media / 1000.0 * $horas * $tarifa)
    $lKwhAc.Text = ('{0:N3} kWh' -f $script:kwh); $lCustoAc.Text = Reais $script:custoAc
    $cpuText = if ($null -eq $m.Carga) { 'CPU sem leitura' } else { ('CPU {0:N0}% (Windows)' -f $m.Carga) }
    $lDetalhe.Text = ('Ultima leitura {0:HH:mm:ss} | tomada estimada | {1} ~{2:N0} W' -f $agora, $cpuText, $m.CpuW) +
        [Environment]::NewLine + ('GPU {0:N0} W ({1}) | tempo coberto: {2:N1} min' -f $m.GpuW, $m.Fonte, ($script:segundos / 60))
    if ($script:pHist.Visible -and ($script:contaTick % 5 -eq 0)) { AtualizarHistorico }
    try {
        $day = $script:hist[$agora.ToString('yyyy-MM-dd')]
        $dayCost = if ($day) { $day.Custo } else { 0 }
        $script:ni.Text = ('Wattcha: ~{0:N0} W | hoje {1}' -f $m.Parede, (Reais $dayCost))
    } catch {}
}
$tick = {
    if ($script:sampleJob) {
        $result = Get-WattchaSampleResult $script:sampleJob
        if ($result.Status -in @('pending','stopping')) { return }
        if ($result.Status -eq 'timeout') {
            $script:lastReading = $null; $script:ultimo = $null
            $script:lDetalhe.Text = 'Leitura atrasou; mantendo a ultima leitura exibida. Nenhum consumo foi somado neste intervalo.'
            return
        }
        $script:sampleJob = $null
        if (-not $script:rodando) { $script:timer.Stop(); return }
        if ($result.Status -eq 'ready') {
            $tarifa = Numero $tTarifa.Text 1.086
            $horas = Numero $tHoras.Text 24; if ($horas -gt 24 -or $horas -le 0) { $horas = 24 }
            AplicarLeituraWattcha $result.Value $tarifa $horas
        } else {
            $script:lastReading = $null; $script:ultimo = $null
            $script:lDetalhe.Text = 'Sem amostra nova. Ultima leitura exibida mantida; intervalo nao contado.'
        }
    }
    if (-not $script:rodando -or [datetimeoffset]::Now -lt $script:nextSample) { return }
    $script:nextSample = [datetimeoffset]::Now.AddMilliseconds($script:samplePeriod)
    try {
        $mon = Numero $tMonitor.Text 0
        $cal = Numero $tCalibracao.Text 100
        if ($cal -lt 50 -or $cal -gt 200) { $cal = 100 }
        $script:sampleJob = Start-WattchaSample $script:hardwareSample $mon ($cal / 100.0) $script:sampleWorker
    } catch { $script:lDetalhe.Text = 'Nao foi possivel iniciar uma nova leitura.'; $script:lastReading = $null; $script:ultimo = $null }
}
$timer.Add_Tick($tick)

function Salvar {
    if ($script:n -lt 1) { return }
    $tarifa = Numero $tTarifa.Text 1.086
    $pasta = [Environment]::GetFolderPath('Desktop')
    $arq = Join-Path $pasta 'wattcha-medicao.txt'
    $linha = ('{0} | {1} | media {2:N0} W | {3:N3} kWh medidos | estimativa mensal {4} | tarifa {5}' -f (Get-Date -Format 'dd/MM/yyyy HH:mm'), $env:COMPUTERNAME, $script:mediaW, $script:kwh, (Reais $script:custoMes), (Reais $tarifa))
    $linha | Out-File -FilePath $arq -Append -Encoding UTF8
}
function IniciarMedicao {
    if ($script:rodando) { return }
    $script:rodando = $true
    $script:segundos = 0.0; $script:n = 0; $script:min = 99999.0; $script:max = 0.0; $script:kwh = 0.0
    $script:inicio = [datetimeoffset]::Now; $script:ultimo = $null; $script:lastReading = $null; $script:kwh = 0.0; $script:custoAc = 0.0; $script:nextSample = [datetimeoffset]::MinValue
    $script:btn.Text = 'PARAR'; $script:btn.BackColor = $script:rosa
    $script:lDetalhe.Text = 'Medindo... os valores aparecem em instantes.'
    $script:timer.Start()
    & $script:tick
}
function PararMedicao {
    if (-not $script:rodando) { return }
    $script:rodando = $false
    if ($script:sampleJob) {
        if (-not $script:sampleJob.Stale) { $script:sampleJob.Stale = $true; try { $script:sampleJob.Cancel = $script:sampleJob.Engine.BeginStop($null,$null) } catch {} }
    } else { $script:timer.Stop() }
    $script:btn.Text = 'INICIAR'; $script:btn.BackColor = $script:amarelo
    SalvarHist; Salvar
    $script:lDetalhe.Text = ($script:lDetalhe.Text + "`r`nParado. Resumo salvo em wattcha-medicao.txt (Area de Trabalho).")
}
$script:autoMedicao = $false
$btn.Add_Click({ if ($script:rodando) { PararMedicao } else { $script:autoMedicao = $false; IniciarMedicao } })

# ---------------- Icone perto do relogio ----------------
function NovoIcone {
    $bmp = New-Object Drawing.Bitmap 32, 32
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.Clear([Drawing.Color]::Transparent)
    $g.FillEllipse((New-Object Drawing.SolidBrush ($script:amarelo)), 1, 1, 30, 30)
    $pts = [Drawing.Point[]]@(
        (New-Object Drawing.Point 18, 3), (New-Object Drawing.Point 9, 18), (New-Object Drawing.Point 15, 18),
        (New-Object Drawing.Point 13, 29), (New-Object Drawing.Point 23, 13), (New-Object Drawing.Point 17, 13))
    $g.FillPolygon((New-Object Drawing.SolidBrush ($script:escuro)), $pts)
    $g.Dispose()
    return [Drawing.Icon]::FromHandle($bmp.GetHicon())
}
$icone = NovoIcone
$f.Icon = $icone
$ni = New-Object Windows.Forms.NotifyIcon
$ni.Icon = $icone; $ni.Text = 'Wattcha - energia do PC'; $ni.Visible = $true

function EsconderJanela {
    $script:f.WindowState = [Windows.Forms.FormWindowState]::Normal
    $script:f.Hide()
    $script:samplePeriod = 5000
    if (-not $script:avisouBandeja) {
        $script:avisouBandeja = $true
        try { $script:ni.ShowBalloonTip(3000, 'Wattcha', 'Continua rodando aqui perto do relogio. Clique duas vezes no icone para abrir.', [Windows.Forms.ToolTipIcon]::Info) } catch {}
    }
}
function AbrirJanela {
    $script:f.Opacity = 1
    $script:f.ShowInTaskbar = $true
    $script:f.Show()
    $script:f.WindowState = [Windows.Forms.FormWindowState]::Normal
    $script:samplePeriod = 2000
    $script:f.TopMost = $true; $script:f.TopMost = $false
    $script:f.Activate()
}
$menu = New-Object Windows.Forms.ContextMenuStrip
[void]$menu.Items.Add('Abrir', $null, { AbrirJanela })
[void]$menu.Items.Add('Sair de vez', $null, { $script:sair = $true; $f.Close() })
$ni.ContextMenuStrip = $menu
$ni.Add_DoubleClick({ AbrirJanela })

$tEvento = New-Object Windows.Forms.Timer
$tEvento.Interval = 700
$tEvento.Add_Tick({
    if ($evQuit -and $evQuit.WaitOne(0)) { $script:sair = $true; $f.Close(); return }
    try { if ($evAbrir -and $evAbrir.WaitOne(0)) { AbrirJanela } } catch {}
})
$tEvento.Start()

$f.Add_Resize({
    if ($f.WindowState -eq [Windows.Forms.FormWindowState]::Minimized -and [bool]$script:cfg.Bandeja) { EsconderJanela }
})
$f.Add_FormClosing({
    param($quem, $e)
    if (-not $script:sair -and [bool]$script:cfg.Bandeja -and $e.CloseReason -eq [Windows.Forms.CloseReason]::UserClosing) {
        $e.Cancel = $true
        EsconderJanela
        return
    }
    $timer.Stop(); $tEvento.Stop()
    if ($script:sampleJob -and -not $script:sampleJob.Stale) { try { [void]$script:sampleJob.Engine.BeginStop($null,$null) } catch {} }
    if ($script:rodando -and -not $Segundo -and -not $script:autoMedicao) { Salvar }
    SalvarHist; SalvarCfg
    try { $ni.Visible = $false; $ni.Dispose() } catch {}
    try { $script:mutex.ReleaseMutex() } catch {}
    if ($evQuit) { $evQuit.Dispose() }
})
$f.Add_Shown({
    if ($Medir -and -not $Segundo) { IniciarMedicao }
    elseif (-not $Segundo) { $script:autoMedicao = $true; IniciarMedicao }   # abriu na mao: ja comeca a medir
    if ($Segundo) {
        IniciarMedicao
        EsconderJanela
        $f.Opacity = 1
    }
})

AtualizarModoAtual
MostrarAba 0
MostrarSub 'vivo'
try {
    $pastaScript = Split-Path -Parent $PSCommandPath
    $arqErro = Join-Path $pastaScript 'erro-wattcha.txt'
    $reais = @($Error | Where-Object { $_.FullyQualifiedErrorId -notmatch 'CmdletizationQuery_NotFound|GetItemPropertyCommand' })
    if ($reais.Count -gt 0) {
        $logTxt = ($reais | ForEach-Object { ($_ | Out-String).Trim() }) -join "`r`n----`r`n"
        Set-Content -Path $arqErro -Value ('Erros ao montar a janela (' + $reais.Count + '):' + "`r`n" + $logTxt) -Encoding UTF8
    } elseif (Test-Path $arqErro) { Remove-Item -Path $arqErro -Force -ErrorAction SilentlyContinue }
} catch {}
if ($Segundo) { $f.Opacity = 0; $f.ShowInTaskbar = $false }
[Windows.Forms.Application]::Run($f)
