# UsageWidget.ps1
# Ventanita flotante (siempre encima) con los limites de plan de Claude y ChatGPT/Codex.
# Arranque: doble clic en "Iniciar widget.vbs" (o: powershell -STA -ExecutionPolicy Bypass -File UsageWidget.ps1)
# Clic izquierdo y arrastrar = mover. Clic derecho = menu.

$ErrorActionPreference = 'Stop'
$script:Version = '1.0.3'

# Registro de arranque por etapas (para diagnosticar cierres sin mensaje)
$script:LogPath = Join-Path $env:TEMP 'usagewidget-startup.log'
function Log($m) { try { "$(Get-Date -Format 'HH:mm:ss.fff') $m" | Out-File $script:LogPath -Append -Encoding UTF8 } catch {} }
try { '' | Out-File $script:LogPath -Encoding UTF8 } catch {}
Log "inicio. PS $($PSVersionTable.PSVersion) | usuario $([Environment]::UserName) | carpeta $PSScriptRoot | CLAUDE_CONFIG_DIR='$env:CLAUDE_CONFIG_DIR'"

# Cualquier error de arranque se muestra en un mensaje y se guarda en error.log
trap {
    $m = "$($_.Exception.Message)`r`n`r`nLinea $($_.InvocationInfo.ScriptLineNumber): $("$($_.InvocationInfo.Line)".Trim())"
    try { $m | Out-File (Join-Path $PSScriptRoot 'error.log') -Encoding UTF8 } catch {}
    try { Add-Type -AssemblyName PresentationFramework; [void][Windows.MessageBox]::Show($m, 'Usage widget - error') } catch { Write-Host $m }
    break
}

if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
    throw "PowerShell esta en modo '$($ExecutionContext.SessionState.LanguageMode)' (politica de empresa). El widget necesita FullLanguage."
}
Log 'modo de lenguaje OK; cargando WPF'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Log 'WPF cargado'

# ---------- Una sola instancia ----------
$created = $false
$script:Mutex = New-Object System.Threading.Mutex($true, 'Local\UsageWidget_Claude_ChatGPT', [ref]$created)
if (-not $created) { Log 'ya hay otra instancia (mutex); saliendo'; return }
Log 'mutex OK'

# ---------- Config ----------
$CfgPath = Join-Path $PSScriptRoot 'config.json'
$script:Cfg = [ordered]@{
    claudeSessionKey = ''     # solo si no usas Claude Code (ver LEEME)
    refreshSeconds   = 120
    idleOpacity      = 0.5    # transparencia sin el raton encima (0.1 - 1)
    minimized        = $false
    collapsedClaude  = $false
    collapsedChatGPT = $false
    left             = $null
    top              = $null
}
function Load-Cfg {
    if (Test-Path $CfgPath) {
        try {
            $j = Get-Content $CfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $j.PSObject.Properties) { $script:Cfg[$p.Name] = $p.Value }
        } catch {}
    }
}
function Save-Cfg {
    try { $script:Cfg | ConvertTo-Json | Set-Content $CfgPath -Encoding UTF8 } catch {}
}
Load-Cfg
if (-not (Test-Path $CfgPath)) { Save-Cfg }

# ---------- Obtencion de datos (se ejecuta en segundo plano) ----------
$Fetch = {
    param($SessionKey)
    $ErrorActionPreference = 'Stop'
    try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch {}

    function ConvTime($v) {
        if ($null -eq $v -or "$v" -eq '') { return $null }
        if ($v -is [datetime]) { return $v.ToLocalTime() }
        if ($v -is [string]) {
            try { return [DateTimeOffset]::Parse($v, [Globalization.CultureInfo]::InvariantCulture).LocalDateTime } catch { return $null }
        }
        try { return [DateTimeOffset]::FromUnixTimeSeconds([long]$v).LocalDateTime } catch { return $null }
    }
    function WinLabel($min, $fallback) {
        $m = 0.0; try { $m = [double]$min } catch {}
        if ($m -le 0) { return $fallback }
        if ($m -ge 10000) { return 'Semana' }
        if ($m -ge 1440) { return ('{0} d' -f [math]::Round($m / 1440)) }
        return ('{0} h' -f [math]::Round($m / 60))
    }
    function Bar($label, $pct, $reset) { [pscustomobject]@{ Label = $label; Pct = [double]$pct; Reset = $reset } }
    function Svc($name, $bars, $note, $ok, $acct) { [pscustomobject]@{ Name = $name; Bars = @($bars); Note = $note; Ok = $ok; Account = $acct } }
    function JwtEmail($jwt) {
        try {
            $p = "$jwt".Split('.')[1].Replace('-', '+').Replace('_', '/')
            switch ($p.Length % 4) { 2 { $p += '==' } 3 { $p += '=' } }
            return ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($p)) | ConvertFrom-Json).email
        } catch { return $null }
    }

    # ----- Claude -----
    function Get-Claude {
        $data = $null; $src = $null; $errs = @(); $acct = $null
        $cdir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
        foreach ($cj in @((Join-Path $cdir '.claude.json'), (Join-Path $env:USERPROFILE '.claude.json'))) {
            if (-not $acct -and (Test-Path $cj)) {
                try {
                    $m = [regex]::Match([IO.File]::ReadAllText($cj), '"oauthAccount"\s*:\s*\{[^{}]*?"emailAddress"\s*:\s*"([^"]+)"')
                    if ($m.Success) { $acct = $m.Groups[1].Value }
                } catch {}
            }
        }
        $cred = Join-Path $cdir '.credentials.json'
        if (Test-Path $cred) {
            try {
                $oa = (Get-Content $cred -Raw | ConvertFrom-Json).claudeAiOauth
                $tok = $oa.accessToken
                $expMs = 0; try { $expMs = [int64]$oa.expiresAt } catch {}
                $nowMs = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                if ($tok -and $expMs -gt 0 -and $expMs -le $nowMs) {
                    # Renovacion automatica: una peticion minima con el cliente oficial (max. 1 vez por hora)
                    $stamp = Join-Path $env:TEMP 'usagewidget-renew.stamp'
                    $recent = (Test-Path $stamp) -and ((Get-Date) - (Get-Item $stamp).LastWriteTime).TotalMinutes -lt 60
                    if (-not $recent) {
                        try {
                            'x' | Out-File $stamp
                            $exe = $null
                            $gc = Get-Command claude -ErrorAction SilentlyContinue | Select-Object -First 1
                            if ($gc) { $exe = $gc.Source }
                            if (-not $exe) {
                                foreach ($c in @((Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\claude.exe'), (Join-Path $env:USERPROFILE '.local\bin\claude.exe'))) { if (Test-Path $c) { $exe = $c; break } }
                            }
                            if ($exe) {
                                $pr = Start-Process -FilePath $exe -ArgumentList '-p', 'ok' -WorkingDirectory $env:TEMP -WindowStyle Hidden -PassThru
                                if (-not $pr.WaitForExit(90000)) { try { $pr.Kill() } catch {} }
                                $oa = (Get-Content $cred -Raw | ConvertFrom-Json).claudeAiOauth
                                $tok = $oa.accessToken
                                try { $expMs = [int64]$oa.expiresAt } catch {}
                            }
                        } catch {}
                    }
                }
                if ($tok -and $expMs -gt 0 -and $expMs -le $nowMs) {
                    # El servidor contesta 429 (no 401) con un token caducado: no llamar y avisar claro
                    $exp = [DateTimeOffset]::FromUnixTimeMilliseconds($expMs).LocalDateTime.ToString('HH:mm')
                    $errs += "Token de Claude Code caducado a las $exp. Usa Claude Code en una terminal (claude) para renovarlo"
                    $tok = $null
                }
                if ($tok) {
                    $data = Invoke-RestMethod -Uri 'https://api.anthropic.com/api/oauth/usage' -TimeoutSec 12 `
                        -Headers @{ Authorization = "Bearer $tok"; 'anthropic-beta' = 'oauth-2025-04-20' } -UserAgent 'claude-code/2.0.0'
                    $src = 'via Claude Code'
                }
            } catch {
                $msg = $_.Exception.Message
                if ($msg -match '401') { $msg = 'token caducado: usa Claude Code en una terminal (claude) para renovarlo' }
                $errs += "Claude Code: $msg"
            }
        } else {
            $errs += "No encuentro $cred (inicia sesion en Claude Code)"
        }
        if (-not $data -and $SessionKey) {
            try {
                $ua = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36'
                $h = @{ Cookie = "sessionKey=$SessionKey" }
                $orgs = @(Invoke-RestMethod -Uri 'https://claude.ai/api/organizations' -Headers $h -UserAgent $ua -TimeoutSec 12 | ForEach-Object { $_ })
                $org = $orgs | Where-Object { $_.capabilities -contains 'chat' } | Select-Object -First 1
                if (-not $org) { $org = $orgs[0] }
                $data = Invoke-RestMethod -Uri "https://claude.ai/api/organizations/$($org.uuid)/usage" -Headers $h -UserAgent $ua -TimeoutSec 12
                $src = 'via claude.ai'
            } catch { $errs += "claude.ai: $($_.Exception.Message)" }
        }
        if (-not $data) {
            if (-not $errs) { $errs = @('Pon tu claudeSessionKey en config.json (clic dcho > Editar config)') }
            return (Svc 'Claude' @() ($errs -join ' | ') $false $acct)
        }
        $bars = @()
        foreach ($k in @(@('five_hour', '5 h'), @('seven_day', 'Semana'), @('seven_day_opus', 'Sem. Opus'), @('seven_day_sonnet', 'Sem. Sonnet'))) {
            $w = $data.($k[0])
            if ($w -and $null -ne $w.utilization) { $bars += Bar $k[1] $w.utilization (ConvTime $w.resets_at) }
        }
        Svc 'Claude' $bars $src $true $acct
    }

    # ----- ChatGPT / Codex -----
    function Get-Codex {
        $name = 'ChatGPT'
        $ch = if ($env:CODEX_HOME) { $env:CODEX_HOME } else { Join-Path $env:USERPROFILE '.codex' }
        $errs = @(); $acct = $null
        $auth = Join-Path $ch 'auth.json'
        if (Test-Path $auth) {
            try {
                $t = (Get-Content $auth -Raw | ConvertFrom-Json).tokens
                $acct = JwtEmail $t.id_token
                if ($t.access_token) {
                    $h = @{ Authorization = "Bearer $($t.access_token)" }
                    if ($t.account_id) { $h['ChatGPT-Account-Id'] = $t.account_id }
                    $r = Invoke-RestMethod -Uri 'https://chatgpt.com/backend-api/wham/usage' -Headers $h -UserAgent 'codex_cli_rs/0.60.0' -TimeoutSec 12
                    $rl = $r.rate_limit
                    $bars = @()
                    foreach ($p in @(@('primary_window', '5 h'), @('secondary_window', 'Semana'))) {
                        $w = $rl.($p[0])
                        if ($w -and $null -ne $w.used_percent) {
                            $min = 0; if ($w.limit_window_seconds) { $min = [double]$w.limit_window_seconds / 60 }
                            $reset = ConvTime $w.reset_at
                            if (-not $reset -and $null -ne $w.reset_after_seconds) { $reset = (Get-Date).AddSeconds([double]$w.reset_after_seconds) }
                            $bars += Bar (WinLabel $min $p[1]) $w.used_percent $reset
                        }
                    }
                    if ($bars.Count) {
                        $note = if ($r.plan_type) { "plan $($r.plan_type)" } else { 'via chatgpt.com' }
                        return (Svc $name $bars $note $true $acct)
                    }
                }
            } catch { $errs += "API: $($_.Exception.Message)" }
        }
        # Alternativa: ultimo dato de limites guardado en los logs de Codex
        $sess = Join-Path $ch 'sessions'
        if (Test-Path $sess) {
            $files = Get-ChildItem $sess -Recurse -File -Filter 'rollout-*.jsonl' -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 5
            foreach ($f in $files) {
                $lines = @(Get-Content $f.FullName -Tail 500 -Encoding UTF8)
                for ($i = $lines.Count - 1; $i -ge 0; $i--) {
                    if ($lines[$i] -notlike '*"rate_limits"*') { continue }
                    try { $o = $lines[$i] | ConvertFrom-Json } catch { continue }
                    $rl = $o.payload.rate_limits
                    if (-not $rl) { $rl = $o.rate_limits }
                    if (-not $rl) { continue }
                    $base = ConvTime $o.timestamp
                    if (-not $base) { $base = $f.LastWriteTime }
                    $bars = @()
                    foreach ($p in @(@('primary', '5 h'), @('secondary', 'Semana'))) {
                        $w = $rl.($p[0])
                        if ($w -and $null -ne $w.used_percent) {
                            $reset = ConvTime $w.resets_at
                            if (-not $reset -and $null -ne $w.resets_in_seconds) { $reset = $base.AddSeconds([double]$w.resets_in_seconds) }
                            $pct = [double]$w.used_percent
                            if ($reset -and $reset -lt (Get-Date)) { $pct = 0; $reset = $null }  # la ventana ya se reinicio
                            $bars += Bar (WinLabel $w.window_minutes $p[1]) $pct $reset
                        }
                    }
                    if ($bars.Count) {
                        $age = [int]((Get-Date) - $base).TotalMinutes
                        return (Svc $name $bars "logs, hace $age min" $true $acct)
                    }
                }
            }
        }
        if (-not $errs) { $errs = @('No encuentro sesion de Codex (ejecuta "codex login")') }
        Svc $name @() ($errs -join ' | ') $false $acct
    }

    [pscustomobject]@{ Claude = (Get-Claude); Codex = (Get-Codex); At = (Get-Date) }
}

# ---------- Ventana ----------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Usage" WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize" SizeToContent="WidthAndHeight"
        FontFamily="Segoe UI" FontSize="11" WindowStartupLocation="Manual">
  <Border x:Name="Root" CornerRadius="10" Background="#EB17171B" BorderBrush="#30FFFFFF"
          BorderThickness="1" Padding="10,7,8,5" Width="280" Cursor="SizeAll">
    <Grid>
      <StackPanel x:Name="Full">
        <StackPanel x:Name="Body"/>
        <DockPanel x:Name="Foot" Margin="0,4,0,0" LastChildFill="True"/>
      </StackPanel>
      <StackPanel x:Name="Mini" Orientation="Horizontal" Visibility="Collapsed"/>
    </Grid>
  </Border>
</Window>
'@
Log 'cargando XAML'
$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
Log 'XAML cargado'
$Root = $win.FindName('Root'); $Body = $win.FindName('Body'); $Foot = $win.FindName('Foot')
$Full = $win.FindName('Full'); $Mini = $win.FindName('Mini')

$BC = New-Object Windows.Media.BrushConverter
$IconFont = New-Object Windows.Media.FontFamily 'Segoe Fluent Icons, Segoe MDL2 Assets'
function Brush($hex) { $BC.ConvertFromString($hex) }
function Th($l, $t, $r, $b) { New-Object Windows.Thickness -ArgumentList $l, $t, $r, $b }
function TB($text, $color, $size = 11) {
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $text; $t.Foreground = (Brush $color); $t.FontSize = $size
    $t.VerticalAlignment = [Windows.VerticalAlignment]::Center
    $t
}
function Icon([int]$code, $size = 10, $color = '#A0FFFFFF') {
    $t = TB ([string][char]$code) $color $size
    $t.FontFamily = $IconFont
    $t
}
function IconBtn([int]$code, $tip, [scriptblock]$action) {
    $b = New-Object Windows.Controls.Border
    $b.Padding = Th 5 3 5 3; $b.CornerRadius = 4; $b.Background = (Brush '#01FFFFFF')
    $b.Cursor = [Windows.Input.Cursors]::Hand; $b.ToolTip = $tip
    $b.VerticalAlignment = [Windows.VerticalAlignment]::Center
    $b.Child = Icon $code 10
    $b.Add_MouseEnter({ $this.Background = (Brush '#30FFFFFF') })
    $b.Add_MouseLeave({ $this.Background = (Brush '#01FFFFFF') })
    $b.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
    $b.Add_MouseLeftButtonUp($action)
    $b
}
function Col($w) {
    $c = New-Object Windows.Controls.ColumnDefinition
    $c.Width = if ($w -eq '*') { New-Object Windows.GridLength -ArgumentList 1, ([Windows.GridUnitType]::Star) } else { New-Object Windows.GridLength -ArgumentList ([double]$w) }
    $c
}
function StarCol([double]$v) {
    $c = New-Object Windows.Controls.ColumnDefinition
    $c.Width = New-Object Windows.GridLength -ArgumentList $v, ([Windows.GridUnitType]::Star)
    $c
}
function ColorFor($p) { if ($p -ge 85) { '#FFE5484D' } elseif ($p -ge 60) { '#FFF5A524' } else { '#FF3FB950' } }
function MaxPct($svc) { if (-not $svc.Ok -or -not $svc.Bars.Count) { return $null }; ($svc.Bars | Measure-Object -Property Pct -Maximum).Maximum }
# "5 h % / semana %": las dos primeras barras (5 h y semanal), cada % con su color
function PctPair($svc, $size) {
    $sp = New-Object Windows.Controls.StackPanel
    $sp.Orientation = [Windows.Controls.Orientation]::Horizontal
    $bars = @(); if ($svc.Ok -and $svc.Bars.Count) { $bars = @($svc.Bars | Select-Object -First 2) }
    if (-not $bars.Count) {
        $x = TB '!' '#FFF5A524' $size; $x.FontWeight = [Windows.FontWeights]::SemiBold
        [void]$sp.Children.Add($x); return $sp
    }
    $i = 0
    foreach ($b in $bars) {
        if ($i -gt 0) { [void]$sp.Children.Add((TB ' / ' '#80FFFFFF' $size)) }
        $x = TB ('{0:0}%' -f $b.Pct) (ColorFor $b.Pct) $size
        $x.FontWeight = [Windows.FontWeights]::SemiBold
        if ($b.Label) { $x.ToolTip = $b.Label }
        [void]$sp.Children.Add($x); $i++
    }
    $sp
}
function FmtReset($t) {
    if (-not $t) { return '' }
    $d = $t - (Get-Date)
    if ($d.TotalSeconds -le 0) { return 'ya' }
    if ($d.TotalDays -ge 1) { return ('{0}d {1}h' -f [int][math]::Floor($d.TotalDays), $d.Hours) }
    if ($d.TotalHours -ge 1) { return ('{0}h {1:00}m' -f [int][math]::Floor($d.TotalHours), $d.Minutes) }
    return ('{0}m' -f [math]::Max(1, [int][math]::Ceiling($d.TotalMinutes)))
}

# ---------- Secciones ----------
function Add-Section($svc, $accent, $first, $key) {
    $collapsed = [bool]$script:Cfg[$key]

    $hdr = New-Object Windows.Controls.DockPanel
    $hdr.Margin = if ($first) { Th 0 0 0 2 } else { Th 0 6 0 2 }
    $hdr.Cursor = [Windows.Input.Cursors]::Hand
    $hdr.Background = (Brush '#01FFFFFF')
    $hdr.Tag = $key
    $hdr.ToolTip = if ($collapsed) { 'Clic para desplegar' } else { 'Clic para replegar' }
    $hdr.Add_MouseLeftButtonDown({ param($s, $e) $e.Handled = $true })
    $hdr.Add_MouseLeftButtonUp({ param($s, $e) Toggle-Section $s.Tag })

    $chev = Icon $(if ($collapsed) { 0xE76C } else { 0xE70D }) 8 '#80FFFFFF'
    $chev.Margin = Th 0 1 5 0
    [Windows.Controls.DockPanel]::SetDock($chev, [Windows.Controls.Dock]::Left)
    [void]$hdr.Children.Add($chev)

    $t = TB $svc.Name $accent 12
    $t.FontWeight = [Windows.FontWeights]::SemiBold
    [Windows.Controls.DockPanel]::SetDock($t, [Windows.Controls.Dock]::Left)
    [void]$hdr.Children.Add($t)

    if ($collapsed) {
        $r = PctPair $svc 11
        $r.Margin = Th 8 0 2 0
        [Windows.Controls.DockPanel]::SetDock($r, [Windows.Controls.Dock]::Right)
        [void]$hdr.Children.Add($r)
    } elseif ($svc.Ok) {
        $n = TB $svc.Note '#60FFFFFF' 9
        $n.Margin = Th 8 0 2 0
        [Windows.Controls.DockPanel]::SetDock($n, [Windows.Controls.Dock]::Right)
        [void]$hdr.Children.Add($n)
    }
    $a = TB ("$($svc.Account)") '#A0FFFFFF' 10
    $a.Margin = Th 6 1 0 0
    $a.TextTrimming = [Windows.TextTrimming]::CharacterEllipsis
    [void]$hdr.Children.Add($a)
    [void]$Body.Children.Add($hdr)
    if ($collapsed) { return }

    if (-not $svc.Ok) {
        $e = TB $svc.Note '#FFF5A524' 9.5
        $e.TextWrapping = [Windows.TextWrapping]::Wrap
        $e.Margin = Th 13 0 0 0
        [void]$Body.Children.Add($e)
        return
    }
    foreach ($b in $svc.Bars) {
        $g = New-Object Windows.Controls.Grid
        $g.Margin = Th 13 1.5 0 1.5
        foreach ($w in '58', '*', '34', '50') { [void]$g.ColumnDefinitions.Add((Col $w)) }

        $l = TB $b.Label '#B0FFFFFF' 10.5
        $p = [math]::Min(100, [math]::Max(0, $b.Pct))
        $track = New-Object Windows.Controls.Border
        $track.Height = 6; $track.CornerRadius = 3; $track.Background = (Brush '#22FFFFFF')
        $track.VerticalAlignment = [Windows.VerticalAlignment]::Center
        $inner = New-Object Windows.Controls.Grid
        [void]$inner.ColumnDefinitions.Add((StarCol $p))
        [void]$inner.ColumnDefinitions.Add((StarCol (100 - $p)))
        $fill = New-Object Windows.Controls.Border
        $fill.CornerRadius = 3; $fill.Background = (Brush (ColorFor $p))
        [void]$inner.Children.Add($fill)
        $track.Child = $inner

        $pc = TB ('{0:0}%' -f $b.Pct) '#FFFFFFFF' 10.5
        $pc.HorizontalAlignment = [Windows.HorizontalAlignment]::Right
        $pc.FontWeight = [Windows.FontWeights]::SemiBold
        $rs = TB (FmtReset $b.Reset) '#80FFFFFF' 9.5
        $rs.HorizontalAlignment = [Windows.HorizontalAlignment]::Right

        $i = 0
        foreach ($el in $l, $track, $pc, $rs) { [Windows.Controls.Grid]::SetColumn($el, $i); [void]$g.Children.Add($el); $i++ }
        if ($b.Reset) { $g.ToolTip = 'Se reinicia el ' + $b.Reset.ToString('ddd dd/MM HH:mm') }
        [void]$Body.Children.Add($g)
    }
}

function Add-MiniItem($svc, $label, $accent) {
    $mp = MaxPct $svc
    $dot = New-Object Windows.Shapes.Ellipse
    $dot.Width = 7; $dot.Height = 7; $dot.Margin = Th 0 0 4 0
    $dot.Fill = (Brush $(if ($null -ne $mp) { ColorFor $mp } else { '#FFF5A524' }))
    $dot.VerticalAlignment = [Windows.VerticalAlignment]::Center
    $n = TB $label $accent 11; $n.FontWeight = [Windows.FontWeights]::SemiBold
    $v = PctPair $svc 11
    $v.Margin = Th 4 0 10 0
    foreach ($el in $dot, $n, $v) { [void]$Mini.Children.Add($el) }
}

# ---------- Pintado ----------
$script:Last = $null
$script:Backoff = 0
$script:StatusText = 'cargando...'
function Render {
    $Body.Children.Clear(); $Mini.Children.Clear(); $Foot.Children.Clear()
    if ([bool]$script:Cfg.minimized) {
        $Full.Visibility = [Windows.Visibility]::Collapsed
        $Mini.Visibility = [Windows.Visibility]::Visible
        $Root.Width = [double]::NaN
        $Root.Padding = Th 9 3 4 3
        if ($script:Last) {
            Add-MiniItem $script:Last.Claude 'Claude' '#FFE8875F'
            Add-MiniItem $script:Last.Codex 'ChatGPT' '#FF6FD3B8'
            $Mini.ToolTip = $script:StatusText
        } else {
            [void]$Mini.Children.Add((TB '...  ' '#A0FFFFFF' 11))
        }
        [void]$Mini.Children.Add((IconBtn 0xE923 'Restaurar' { Toggle-Min }))
        return
    }
    $Full.Visibility = [Windows.Visibility]::Visible
    $Mini.Visibility = [Windows.Visibility]::Collapsed
    $Root.Width = 280
    $Root.Padding = Th 10 7 8 5
    if ($script:Last) {
        Add-Section $script:Last.Claude '#FFE8875F' $true 'collapsedClaude'
        Add-Section $script:Last.Codex '#FF6FD3B8' $false 'collapsedChatGPT'
    }
    $bMin = IconBtn 0xE921 'Minimizar' { Toggle-Min }
    $bRef = IconBtn 0xE72C 'Actualizar ahora' { Start-Refresh }
    foreach ($b in $bMin, $bRef) { [Windows.Controls.DockPanel]::SetDock($b, [Windows.Controls.Dock]::Right); [void]$Foot.Children.Add($b) }
    $st = TB $script:StatusText '#70FFFFFF' 9
    $st.TextTrimming = [Windows.TextTrimming]::CharacterEllipsis
    [void]$Foot.Children.Add($st)
}
function Set-Status($text) { $script:StatusText = $text; Render }

# ---------- Plegar / minimizar ----------
$script:AnchorRight = $null
function Toggle-Section($key) {
    $script:Cfg[$key] = -not [bool]$script:Cfg[$key]
    Save-Cfg; Render
}
function Toggle-Min {
    $script:AnchorRight = $win.Left + $win.ActualWidth   # mantiene fijo el borde derecho
    $script:Cfg.minimized = -not [bool]$script:Cfg.minimized
    Save-Cfg; Render
}
$win.Add_SizeChanged({
    if ($null -ne $script:AnchorRight) { $win.Left = $script:AnchorRight - $win.ActualWidth; $script:AnchorRight = $null }
})

# ---------- Transparencia con hover ----------
function Idle-Opacity { $o = 0.5; try { $o = [double]$script:Cfg.idleOpacity } catch {}; [math]::Min([double]1, [math]::Max([double]0.1, [double]$o)) }
function Fade($to) {
    $an = New-Object Windows.Media.Animation.DoubleAnimation -ArgumentList ([double]$to), (New-Object Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(160)))
    $win.BeginAnimation([Windows.UIElement]::OpacityProperty, $an)
}
$win.Opacity = Idle-Opacity

# Por defecto la ventana deja pasar el raton (clics hacia lo que hay detras).
# Con el cursor encima + Ctrl pulsado se vuelve opaca e interactiva.
Add-Type -Namespace UW -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern int GetWindowLong(System.IntPtr h, int i);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern int SetWindowLong(System.IntPtr h, int i, int v);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern bool GetWindowRect(System.IntPtr h, out RECT r);
[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern short GetAsyncKeyState(int k);
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] public struct POINT { public int X, Y; }
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
'@
$script:Hwnd = [IntPtr]::Zero
$script:Interactive = $null
function Set-Interactive([bool]$on) {
    if ($script:Interactive -eq $on) { return }
    $script:Interactive = $on
    $GWL_EXSTYLE = -20; $WS_EX_TRANSPARENT = 0x20; $WS_EX_LAYERED = 0x80000
    $ex = [UW.Native]::GetWindowLong($script:Hwnd, $GWL_EXSTYLE)
    if ($on) { $ex = $ex -band (-bnot $WS_EX_TRANSPARENT) } else { $ex = $ex -bor $WS_EX_TRANSPARENT -bor $WS_EX_LAYERED }
    $prev = [UW.Native]::SetWindowLong($script:Hwnd, $GWL_EXSTYLE, $ex)
    Log ("Set-Interactive {0}: hwnd={1} estilo {2:X} -> {3:X} (ahora {4:X})" -f $on, $script:Hwnd, $prev, $ex, [UW.Native]::GetWindowLong($script:Hwnd, $GWL_EXSTYLE))
    if ($on) { Fade 1 } else { Fade (Idle-Opacity) }
}
function Check-Hover {
    if ($script:Hwnd -eq [IntPtr]::Zero) { return }
    $pt = New-Object UW.Native+POINT; $rc = New-Object UW.Native+RECT
    [void][UW.Native]::GetCursorPos([ref]$pt); [void][UW.Native]::GetWindowRect($script:Hwnd, [ref]$rc)
    $inside = ($pt.X -ge $rc.L -and $pt.X -lt $rc.R -and $pt.Y -ge $rc.T -and $pt.Y -lt $rc.B)
    $ctrl = ([UW.Native]::GetAsyncKeyState(0x11) -band 0x8000) -ne 0
    $busy = ([UW.Native]::GetAsyncKeyState(0x01) -band 0x8000) -ne 0   # boton izq. pulsado (arrastre)
    if ($Root.ContextMenu.IsOpen) { return }                            # menu abierto: no cambiar
    if ($script:Interactive) { $want = ($inside -and ($ctrl -or $busy)) } else { $want = ($inside -and $ctrl) }
    Set-Interactive $want
}

# ---------- Refresco en segundo plano ----------
$script:Job = $null
function Start-Refresh {
    if ($script:Job) { return }
    Load-Cfg
    $ps = [powershell]::Create()
    [void]$ps.AddScript($Fetch.ToString()).AddArgument([string]$script:Cfg.claudeSessionKey)
    $script:Job = @{ PS = $ps; Handle = $ps.BeginInvoke() }
    Set-Status 'actualizando...'
}

$poll = New-Object Windows.Threading.DispatcherTimer
$poll.Interval = [TimeSpan]::FromMilliseconds(400)
$poll.Add_Tick({
    if ($script:Job -and $script:Job.Handle.IsCompleted) {
        $res = $null; $err = ''
        try {
            $out = $script:Job.PS.EndInvoke($script:Job.Handle)
            if ($out.Count) { $res = $out[$out.Count - 1] }
            if (-not $res -and $script:Job.PS.Streams.Error.Count) { $err = $script:Job.PS.Streams.Error[0].ToString() }
        } catch { $err = $_.Exception.Message }
        $script:Job.PS.Dispose(); $script:Job = $null
        if ($res) {
            # Limite de peticiones (429): conservar los ultimos datos buenos y espaciar los reintentos
            $base = [math]::Max(30, [int]$script:Cfg.refreshSeconds)
            $limited = ($res.Claude -and -not $res.Claude.Ok -and ("$($res.Claude.Note)" -match '429|Too Many'))
            if ($limited) {
                $script:Backoff = [math]::Min(900, [math]::Max($base, $script:Backoff) * 2)
                if ($script:Last -and $script:Last.Claude -and $script:Last.Claude.Ok) {
                    $old = $script:Last.Claude
                    $res.Claude = [pscustomobject]@{ Name = $old.Name; Bars = $old.Bars; Ok = $true; Account = $old.Account
                        Note = "datos anteriores (429), reintento en $($script:Backoff) s" }
                } else {
                    $res.Claude.Note = "429 demasiadas peticiones, reintento en $($script:Backoff) s"
                }
                $refresh.Interval = [TimeSpan]::FromSeconds($script:Backoff)
            } elseif ($script:Backoff -gt 0) {
                $script:Backoff = 0
                $refresh.Interval = [TimeSpan]::FromSeconds($base)
            }
        }
        if ($res) { $script:Last = $res; $fmt = 'HH:mm'; try { if ([double]$script:Cfg.refreshSeconds -lt 60) { $fmt = 'HH:mm:ss' } } catch {}; Set-Status ('actualizado ' + $res.At.ToString($fmt)) }
        else { Set-Status "error: $err" }
    }
})
$poll.Start()

$refresh = New-Object Windows.Threading.DispatcherTimer
$refresh.Interval = [TimeSpan]::FromSeconds([math]::Max(30, [int]$script:Cfg.refreshSeconds))
$refresh.Add_Tick({ Start-Refresh })
$refresh.Start()

$tick = New-Object Windows.Threading.DispatcherTimer   # actualiza las cuentas atras
$tick.Interval = [TimeSpan]::FromSeconds(30)
$tick.Add_Tick({ if (-not $script:Job) { Render } })
$tick.Start()

# ---------- Interaccion ----------
$Root.Add_MouseLeftButtonDown({ try { $win.DragMove() } catch {} })
$Root.Add_MouseLeftButtonUp({ $script:Cfg.left = [int]$win.Left; $script:Cfg.top = [int]$win.Top; Save-Cfg })

$menu = New-Object Windows.Controls.ContextMenu
function Add-Item($header, [scriptblock]$action) {
    $mi = New-Object Windows.Controls.MenuItem
    $mi.Header = $header; $mi.Add_Click($action)
    [void]$menu.Items.Add($mi)
}
Add-Item 'Actualizar ahora' { Start-Refresh }
Add-Item 'Minimizar / restaurar' { Toggle-Min }
Add-Item 'Editar config.json' { Start-Process notepad.exe -ArgumentList "`"$CfgPath`"" }
Add-Item 'Abrir uso en claude.ai' { Start-Process 'https://claude.ai/settings/usage' }
Add-Item 'Abrir uso de Codex en ChatGPT' { Start-Process 'https://chatgpt.com/codex/settings/usage' }
[void]$menu.Items.Add((New-Object Windows.Controls.Separator))
$verItem = New-Object Windows.Controls.MenuItem
$verItem.Header = "Usage Widget v$script:Version"; $verItem.IsEnabled = $false
[void]$menu.Items.Add($verItem)
Add-Item 'Salir' { $win.Close() }
$Root.ContextMenu = $menu

Render
$win.Add_Loaded({
  try {
    Log 'Loaded: inicio'
    $vs = @{ L = [Windows.SystemParameters]::VirtualScreenLeft; T = [Windows.SystemParameters]::VirtualScreenTop
             W = [Windows.SystemParameters]::VirtualScreenWidth; H = [Windows.SystemParameters]::VirtualScreenHeight }
    $l = $script:Cfg.left; $t = $script:Cfg.top
    Log "Loaded: pantalla virtual L=$($vs.L) T=$($vs.T) W=$($vs.W) H=$($vs.H); ventana $($win.ActualWidth) x $($win.ActualHeight); cfg left='$l' top='$t'"
    if ($null -ne $l -and $null -ne $t -and $l -ge $vs.L -and $t -ge $vs.T -and ($l + $win.ActualWidth) -le ($vs.L + $vs.W) -and ($t + $win.ActualHeight) -le ($vs.T + $vs.H)) {
        $win.Left = $l; $win.Top = $t
    } else {
        $wa = [Windows.SystemParameters]::WorkArea
        $win.Left = $wa.Right - $win.ActualWidth - 16
        $win.Top = $wa.Top + 16
    }
    $win.Topmost = $true
    $script:Hwnd = (New-Object Windows.Interop.WindowInteropHelper $win).Handle
    Set-Interactive $false                       # empieza como capa transparente al raton
    $script:HoverTimer = New-Object Windows.Threading.DispatcherTimer
    $script:HoverTimer.Interval = [TimeSpan]::FromMilliseconds(60)
    $script:HoverTimer.Add_Tick({ try { Check-Hover } catch { Log "hover ERROR $($_.Exception.Message)" } })
    $script:HoverTimer.Start()
    Log "Loaded: colocada en Left=$($win.Left) Top=$($win.Top) Visible=$($win.IsVisible) Opacity=$($win.Opacity)"
    Start-Refresh
    Log 'Loaded: fin'
  } catch { Log "Loaded: ERROR $($_.Exception.Message) en linea $($_.InvocationInfo.ScriptLineNumber)" }
})
$win.Add_ContentRendered({ Log 'ContentRendered (la ventana se ha dibujado)' })
$win.Add_Closing({
    $script:Cfg.left = [int]$win.Left; $script:Cfg.top = [int]$win.Top; Save-Cfg
    $poll.Stop(); $refresh.Stop(); $tick.Stop(); try { $script:HoverTimer.Stop() } catch {}
})

Log 'antes de ShowDialog'
try {
    [void]$win.ShowDialog()
    Log 'ShowDialog termino (ventana cerrada)'
} catch {
    [Windows.MessageBox]::Show("Usage widget: $($_.Exception.Message)", 'Usage widget') | Out-Null
} finally {
    try { $script:Mutex.ReleaseMutex() } catch {}
}
