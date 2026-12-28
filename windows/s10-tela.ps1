<#
  S10 na tela do Windows (scrcpy). O S10 fica no USB do anvil; o adb dele chega ao contêiner anvil-dev-personal pelo
  anvil-s10-adb (127.0.0.1:5037 lá dentro, ver anvil/adb/README.md). Um ssh só, o mesmo acesso do VS Code Remote-SSH:
    -L 127.0.0.1:15037 -> 127.0.0.1:5037    (porta 15037 para não brigar com um adb local do Windows)
    -L 127.0.0.1:27183 -> 127.0.0.1:27183   (vídeo e controle do scrcpy com --force-adb-forward)
  Nenhuma porta nova fica aberta na rede. Ao fechar a janela do scrcpy, o túnel é encerrado.

  Uso:  s10-tela.ps1 [-Rapido] [-Maquina <apelido ssh>] [-Serial <serial>] [-Extra '--turn-screen-off','--show-touches']
        s10-tela.ps1 -Atalhos [-Maquina <apelido ssh>]   cria "S10 tela" na área de trabalho e no menu Iniciar
                                                         (Ctrl+Alt+S) e sai; -Pausar é o que os atalhos usam
  Variáveis só para testes: S10_SSH, S10_SCRCPY, S10_TUNNEL_HOST, S10_TUNNEL_TIMEOUT, S10_ATALHOS_SIMULAR
#>
param(
    [switch]$Rapido,
    [string]$Maquina = '',
    [string]$Serial = '',
    [switch]$Atalhos,
    [switch]$Pausar,
    [string[]]$Extra = @()
)
$ErrorActionPreference = 'Stop'

$AdbPort = 15037
$ScrPort = 27183
$Remote = '127.0.0.1:5037'
$Ssh = if ($env:S10_SSH) { $env:S10_SSH } else { 'ssh' }
$Scrcpy = if ($env:S10_SCRCPY) { $env:S10_SCRCPY } else { 'scrcpy' }
$TunnelHost = if ($Maquina) { $Maquina } elseif ($env:S10_TUNNEL_HOST) { $env:S10_TUNNEL_HOST } else { 'claude@anvil-dev-personal' }
$Timeout = if ($env:S10_TUNNEL_TIMEOUT) { [int]$env:S10_TUNNEL_TIMEOUT } else { 15 }

function Test-Port([int]$Port) {
    $c = [System.Net.Sockets.TcpClient]::new()
    try {
        $t = $c.ConnectAsync('127.0.0.1', $Port)
        return ($t.Wait(300) -and $c.Connected)
    } catch { return $false } finally { $c.Dispose() }
}

# a janela aberta pelo atalho fecharia antes de dar para ler o erro
function Exit-Tela([int]$Code) {
    if ($Pausar -and $Code -ne 0) { Read-Host 'Enter para fechar' | Out-Null }
    exit $Code
}

function New-Atalho([string]$Pasta, [string]$Tecla) {
    $lnk = "$Pasta\S10 tela.lnk"
    $argumentos = "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Pausar"
    if ($Maquina) { $argumentos += " -Maquina `"$Maquina`"" }
    if ($env:S10_ATALHOS_SIMULAR) { Write-Output "$lnk [$Tecla] powershell.exe $argumentos"; return }
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($lnk)
    $s.TargetPath = 'powershell.exe'
    $s.Arguments = $argumentos
    $s.Description = 'Tela do S10 (scrcpy)'
    if ($Tecla) { $s.Hotkey = $Tecla }
    $exe = Get-Command $Scrcpy -ErrorAction SilentlyContinue
    if ($exe) { $s.IconLocation = "$($exe.Source),0" }
    $s.Save()
    Write-Output "atalho: $lnk"
}

if ($Atalhos) {
    # a tecla fica só no do menu Iniciar: a mesma tecla em dois atalhos é ambígua para o Windows
    New-Atalho ([Environment]::GetFolderPath('Programs')) 'CTRL+ALT+S'
    New-Atalho ([Environment]::GetFolderPath('Desktop')) ''
    exit 0
}

if (-not (Get-Command $Scrcpy -ErrorAction SilentlyContinue)) {
    Write-Host "scrcpy não encontrado. Instale: winget install Genymobile.scrcpy (e abra um terminal novo)"
    Exit-Tela 1
}
if (Test-Port $AdbPort) {
    Write-Host "a porta 127.0.0.1:$AdbPort já está em uso (outro s10-tela aberto?). Feche-o e tente de novo."
    Exit-Tela 1
}

$sshArgs = @('-N', '-o', 'ExitOnForwardFailure=yes', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8',
    '-o', 'ServerAliveInterval=15', '-o', 'ServerAliveCountMax=3',
    '-L', "127.0.0.1:${AdbPort}:${Remote}", '-L', "127.0.0.1:${ScrPort}:127.0.0.1:${ScrPort}", $TunnelHost)
Write-Host "túnel até o adb do S10 ($TunnelHost) ..."
$tunnel = Start-Process -FilePath $Ssh -ArgumentList $sshArgs -NoNewWindow -PassThru

try {
    $deadline = (Get-Date).AddSeconds($Timeout)
    while (-not (Test-Port $AdbPort)) {
        if ($tunnel.HasExited) {
            Write-Host "o túnel não subiu (ssh saiu com código $($tunnel.ExitCode)). Teste: ssh $TunnelHost"
            Exit-Tela 1
        }
        if ((Get-Date) -gt $deadline) {
            Write-Host "o túnel não respondeu em $Timeout s. Teste: ssh $TunnelHost"
            Exit-Tela 1
        }
        Start-Sleep -Milliseconds 200
    }

    # o adb do scrcpy fala com o servidor do contêiner pela porta do túnel
    $env:ANDROID_ADB_SERVER_PORT = "$AdbPort"
    # --port fixa: sem ela o scrcpy pularia para a 27184, que não está no túnel
    $base = @('--force-adb-forward', "--port=$ScrPort", '--no-audio', '--stay-awake', '--window-title=S10')
    if ($Serial) { $base += "--serial=$Serial" }
    if ($Rapido) {
        $base += @('--max-size=1024', '--video-bit-rate=4M')
        $codecs = @('h264')
    } else {
        $base += @('--max-size=1440', '--video-bit-rate=8M', '--max-fps=60')
        $codecs = @('h265', 'h264')
    }
    $rc = 1
    foreach ($codec in $codecs) {
        $start = Get-Date
        & $Scrcpy @base "--video-codec=$codec" @Extra
        $rc = $LASTEXITCODE
        # falha logo no começo com h265 = o aparelho recusou o codec: tenta o próximo
        if ($rc -eq 0 -or ((Get-Date) - $start).TotalSeconds -ge 10) { break }
        Write-Host "$codec recusado, tentando o próximo codec..."
    }
    Exit-Tela $rc
} finally {
    if (-not $tunnel.HasExited) { Stop-Process -Id $tunnel.Id -Force -ErrorAction SilentlyContinue }
}
