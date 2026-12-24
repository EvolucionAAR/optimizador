# ==========================================================
#   OPTIMIZADOR (PC + Celular)
#   Pantalla de inicio con dos tarjetas: PC y Celular.
#   Cada programa se carga recién cuando entrás (arranque más rápido).
# ==========================================================
$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic
[System.Windows.Forms.Application]::EnableVisualStyles()

$esAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $esAdmin -and $PSCommandPath) {
    try { Start-Process powershell.exe -Verb RunAs -ArgumentList ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $PSCommandPath + '"') } catch {}
    return
}

# --- Una sola ventana a la vez ---
$script:FlagUpd = [IO.Path]::Combine($env:LOCALAPPDATA, 'OptimizadorPC', 'actualizando.flag')
$script:Mutex = New-Object System.Threading.Mutex($false, 'OptimizadorPC_Instancia_Unica')
$tengo = $false
try { $tengo = $script:Mutex.WaitOne(0) } catch { $tengo = $true }
if (-not $tengo) {
    # ¿Se está actualizando? Entonces espero a que la ventana vieja cierre
    $actualizando = $false
    try { if ((Test-Path -LiteralPath $script:FlagUpd) -and (((Get-Date) - (Get-Item -LiteralPath $script:FlagUpd).LastWriteTime).TotalSeconds -lt 40)) { $actualizando = $true } } catch {}
    if ($actualizando) { try { $tengo = $script:Mutex.WaitOne(20000) } catch { $tengo = $true } }
    if (-not $tengo) {
        # Ya hay una ventana abierta: la traigo al frente y salgo
        try {
            Add-Type -Namespace OptWin -Name U -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetForegroundWindow(System.IntPtr h); [DllImport("user32.dll")] public static extern bool ShowWindowAsync(System.IntPtr h, int n);' -ErrorAction SilentlyContinue
            foreach ($p in @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $PID -and $_.MainWindowTitle -like 'Optimizador*' -and $_.MainWindowHandle -ne 0 })) {
                [OptWin.U]::ShowWindowAsync($p.MainWindowHandle, 9) | Out-Null
                [OptWin.U]::SetForegroundWindow($p.MainWindowHandle) | Out-Null
            }
        } catch {}
        return
    }
}
try { Remove-Item -LiteralPath $script:FlagUpd -Force -ErrorAction SilentlyContinue } catch {}

# --- Contenido de los dos programas y sus imágenes ---
$CodigoPC = '##CODIGO_PC##'
$CodigoCel = '##CODIGO_CEL##'
$ImagenPC = '##IMG_PC##'
$ImagenCel = '##IMG_CEL##'

function Leer-Imagen([string]$b64) {
    $ms = New-Object System.IO.MemoryStream(, [Convert]::FromBase64String($b64))
    return [System.Drawing.Image]::FromStream($ms)
}
function Leer-ImagenArchivo([string]$ruta) {
    $ms = New-Object System.IO.MemoryStream(, [System.IO.File]::ReadAllBytes($ruta))
    return [System.Drawing.Image]::FromStream($ms)
}
# Foto real de la tarjeta: se descarga una sola vez y queda guardada en la PC.
# Si no hay internet, se usa el dibujo de respaldo.
$CarpetaImg = Join-Path $env:LOCALAPPDATA 'OptimizadorPC\img'
function Foto-Tarjeta([string]$nombre, [string]$url, [string]$respaldo) {
    $f = Join-Path $CarpetaImg $nombre
    if (-not (Test-Path -LiteralPath $f)) {
        try {
            if (-not (Test-Path -LiteralPath $CarpetaImg)) { New-Item -ItemType Directory -Path $CarpetaImg -Force | Out-Null }
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $req = [System.Net.HttpWebRequest]::Create($url)
            $req.Timeout = 6000; $req.ReadWriteTimeout = 6000
            $resp = $req.GetResponse()
            $ms = New-Object System.IO.MemoryStream
            $resp.GetResponseStream().CopyTo($ms); $resp.Close()
            $tmp = $f + '.tmp'
            [System.IO.File]::WriteAllBytes($tmp, $ms.ToArray())
            Move-Item -LiteralPath $tmp -Destination $f -Force
        } catch {}
    }
    if (Test-Path -LiteralPath $f) {
        try { return @{ Img = (Leer-ImagenArchivo $f); Foto = $true } } catch { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    }
    return @{ Img = (Leer-Imagen $respaldo); Foto = $false }
}
function Color([string]$h) { return [System.Drawing.ColorTranslator]::FromHtml($h) }
function Doble-Buffer($c) {
    $p = [System.Windows.Forms.Control].GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'NonPublic, Instance')
    $p.SetValue($c, $true, $null)
}
function Ruta-Redonda([single]$x, [single]$y, [single]$w, [single]$h, [single]$r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc(($x + $w - $d), $y, $d, $d, 270, 90)
    $p.AddArc(($x + $w - $d), ($y + $h - $d), $d, $d, 0, 90)
    $p.AddArc($x, ($y + $h - $d), $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}
function Mostrar-Error($err) {
    try {
        $d = Join-Path $env:LOCALAPPDATA 'OptimizadorPC\app'
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
        $e = Join-Path $d 'error.txt'
        [System.IO.File]::WriteAllText($e, ('Hubo un problema. Sacale una captura a esto y mandasela a Claude:' + "`r`n`r`n" + ($err | Out-String)))
        Start-Process notepad.exe -ArgumentList ('"' + $e + '"')
    } catch {}
}

$cFondoA = Color '#050b1f'
$cFondoB = Color '#0b1d4a'
$cTexto = Color '#f4f7ff'
$cTexto2 = Color '#a3b4da'
$cBorde = Color '#2b4790'
$cAcento = Color '#2f7bff'
$cBrillo = Color '#9cc8ff'
$cBoton = Color '#152a62'
$fTitulo = New-Object System.Drawing.Font('Segoe UI Light', 34)
$fSubtitulo = New-Object System.Drawing.Font('Segoe UI', 13)
$fTarjeta = New-Object System.Drawing.Font('Segoe UI Light', 28)
$fDescTarjeta = New-Object System.Drawing.Font('Segoe UI', 10)
$fBoton = New-Object System.Drawing.Font('Segoe UI Semibold', 12)

$icono = $null
try { if ($env:OPTPC_EXE -and (Test-Path -LiteralPath $env:OPTPC_EXE)) { $icono = [System.Drawing.Icon]::ExtractAssociatedIcon($env:OPTPC_EXE) } } catch {}

# ==========================================================
#   Ventana de inicio
# ==========================================================
$inicio = New-Object System.Windows.Forms.Form
$inicio.Text = 'Optimizador'
# Tamaño que entra en cualquier pantalla (también en las de 1366 x 768)
$zona = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$script:TamInicio = New-Object System.Drawing.Size([Math]::Min(920, $zona.Width - 60), [Math]::Min(600, $zona.Height - 40))
$script:TamApp = $script:TamInicio
$script:MinApp = New-Object System.Drawing.Size([Math]::Min(820, $zona.Width - 20), [Math]::Min(540, $zona.Height - 20))
$inicio.Size = $script:TamInicio
$inicio.MinimumSize = New-Object System.Drawing.Size([Math]::Min(760, $zona.Width - 20), [Math]::Min(540, $zona.Height - 20))
$ArchivoVentana = [System.IO.Path]::Combine([Environment]::GetFolderPath('ApplicationData'), 'OptimizadorPC', 'ventana.txt')
try { if ((Test-Path -LiteralPath $ArchivoVentana) -and ([System.IO.File]::ReadAllText($ArchivoVentana).Trim() -eq 'max')) { $inicio.WindowState = 'Maximized' } } catch {}
$inicio.StartPosition = 'CenterScreen'
$inicio.BackColor = $cFondoA
$inicio.ForeColor = $cTexto
if ($icono) { $inicio.Icon = $icono }
Doble-Buffer $inicio
$inicio.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = 'AntiAlias'
    $w = [Math]::Max(1, $s.ClientSize.Width); $h = [Math]::Max(1, $s.ClientSize.Height)
    $grad = New-Object System.Drawing.Drawing2D.LinearGradientBrush((New-Object System.Drawing.Rectangle(0, 0, $w, $h)), $cFondoA, $cFondoB, [single]90)
    $g.FillRectangle($grad, 0, 0, $w, $h); $grad.Dispose()
    # luces suaves de fondo
    foreach ($luz in @(@(0.22, 0.30, 0.55, 46), @(0.80, 0.78, 0.60, 38))) {
        $rw = [int]($w * $luz[2]); $rx = [int]($w * $luz[0] - $rw / 2); $ry = [int]($h * $luz[1] - $rw / 2)
        $ruta = New-Object System.Drawing.Drawing2D.GraphicsPath
        $ruta.AddEllipse($rx, $ry, $rw, $rw)
        $pb = New-Object System.Drawing.Drawing2D.PathGradientBrush($ruta)
        $pb.CenterColor = [System.Drawing.Color]::FromArgb($luz[3], 47, 123, 255)
        $pb.SurroundColors = @([System.Drawing.Color]::FromArgb(0, 47, 123, 255))
        $g.FillPath($pb, $ruta); $pb.Dispose(); $ruta.Dispose()
    }
    $fl = [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, NoPrefix'
    [System.Windows.Forms.TextRenderer]::DrawText($g, 'OPTIMIZADOR', $fTitulo, (New-Object System.Drawing.Rectangle(0, 34, $w, 64)), $cTexto, $fl)
    [System.Windows.Forms.TextRenderer]::DrawText($g, '¿Qué querés optimizar hoy?', $fSubtitulo, (New-Object System.Drawing.Rectangle(0, 96, $w, 30)), $cTexto2, $fl)
})
$inicio.Add_Resize({ Ubicar-Tarjetas; $this.Invalidate() })

function New-TarjetaInicio([string]$cual, [string]$titulo, [string]$desc, $imagen) {
    $esFoto = [bool]$imagen.Foto; $imagen = $imagen.Img
    $t = New-Object System.Windows.Forms.Panel
    $t.BackColor = [System.Drawing.Color]::Transparent
    $t.Cursor = [System.Windows.Forms.Cursors]::Hand
    $t.Tag = @{ Cual = $cual; Titulo = $titulo; Desc = $desc; Img = $imagen; Foto = $esFoto; H = $false; Cargando = $false }
    Doble-Buffer $t
    $t.Add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.SmoothingMode = 'AntiAlias'
        $g.InterpolationMode = 'HighQualityBicubic'
        $d = $s.Tag
        $m = 16; if ($d.H) { $m = 6 }
        $w = $s.Width - 2 * $m; $h = $s.Height - 2 * $m
        if ($w -lt 50 -or $h -lt 50) { return }
        $ruta = Ruta-Redonda $m $m $w $h 26
        if ($d.H) {
            foreach ($k in @(@(12, 22), @(8, 40), @(4, 80))) {
                $p = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb($k[1], 156, 200, 255), $k[0])
                $p.LineJoin = 'Round'; $g.DrawPath($p, $ruta); $p.Dispose()
            }
        }
        $rect = New-Object System.Drawing.Rectangle($m, $m, $w, $h)
        $br = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, [System.Drawing.Color]::FromArgb(225, 24, 46, 104), [System.Drawing.Color]::FromArgb(235, 8, 16, 42), [single]90)
        $g.FillPath($br, $ruta); $br.Dispose()
        $g.SetClip($ruta)
        $alto = [int]($h * 0.4)
        $hl = New-Object System.Drawing.Drawing2D.LinearGradientBrush((New-Object System.Drawing.Rectangle($m, $m, $w, ($alto + 1))), [System.Drawing.Color]::FromArgb(34, 255, 255, 255), [System.Drawing.Color]::FromArgb(0, 255, 255, 255), [single]90)
        $g.FillRectangle($hl, $m, $m, $w, $alto); $hl.Dispose()
        $g.ResetClip()
        if ($d.H) { $p = New-Object System.Drawing.Pen($cBrillo, 2) } else { $p = New-Object System.Drawing.Pen($cBorde, 1) }
        $g.DrawPath($p, $ruta); $p.Dispose(); $ruta.Dispose()
        # imagen
        $prop = $d.Img.Height / [double]$d.Img.Width
        if ($d.Foto) {
            $iw = $w - 24; $ih = [int]($iw * $prop)
            $maxIh = [int][Math]::Min($h * 0.64, $h - 168)
            if ($ih -gt $maxIh) { $ih = $maxIh; $iw = [int]($ih / $prop) }
            $ix = [int]($m + ($w - $iw) / 2); $iy = $m + 12
            $ri = Ruta-Redonda $ix $iy $iw $ih 18
            $g.SetClip($ri)
            $g.DrawImage($d.Img, $ix, $iy, $iw, $ih)
            if (-not $d.H) {
                $os = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(38, 4, 10, 30))
                $g.FillRectangle($os, $ix, $iy, $iw, $ih); $os.Dispose()
            }
            $fy = $iy + [int]($ih * 0.6); $fh = $ih - [int]($ih * 0.6) + 2
            $fd = New-Object System.Drawing.Drawing2D.LinearGradientBrush((New-Object System.Drawing.Rectangle($ix, ($fy - 1), $iw, ($fh + 2))), [System.Drawing.Color]::FromArgb(0, 10, 20, 52), [System.Drawing.Color]::FromArgb(235, 10, 20, 52), [single]90)
            $g.FillRectangle($fd, $ix, $fy, $iw, $fh); $fd.Dispose()
            $g.ResetClip()
            $pi = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(70, 156, 200, 255), 1)
            $g.DrawPath($pi, $ri); $pi.Dispose(); $ri.Dispose()
            $y = $iy + $ih - 4
        } else {
            $iw = $w - 30; $ih = [int]($iw * $prop)
            $maxIh = [int][Math]::Min($h * 0.64, $h - 168)
            if ($ih -gt $maxIh) { $ih = $maxIh; $iw = [int]($ih / $prop) }
            $g.DrawImage($d.Img, [int]($m + ($w - $iw) / 2), ($m + 10), $iw, $ih)
            $y = $m + 10 + $ih
        }
        $fl = [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, NoPrefix'
        [System.Windows.Forms.TextRenderer]::DrawText($g, $d.Titulo, $fTarjeta, (New-Object System.Drawing.Rectangle($m, $y, $w, 50)), $cTexto, $fl)
        [System.Windows.Forms.TextRenderer]::DrawText($g, $d.Desc, $fDescTarjeta, (New-Object System.Drawing.Rectangle(($m + 20), ($y + 48), ($w - 40), 26)), $cTexto2, $fl)
        # botón "Entrar"
        $bw = 190; $bh = 44
        $bx = [int]($m + ($w - $bw) / 2); $by = $m + $h - $bh - 22
        $rb = Ruta-Redonda $bx $by $bw $bh 22
        if ($d.H -or $d.Cargando) { $cb = $cAcento } else { $cb = $cBoton }
        $pb = New-Object System.Drawing.SolidBrush($cb); $g.FillPath($pb, $rb); $pb.Dispose()
        $pe = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(120, 156, 200, 255), 1); $g.DrawPath($pe, $rb); $pe.Dispose(); $rb.Dispose()
        $txt = 'Entrar'; if ($d.Cargando) { $txt = 'Abriendo...' }
        [System.Windows.Forms.TextRenderer]::DrawText($g, $txt, $fBoton, (New-Object System.Drawing.Rectangle($bx, $by, $bw, $bh)), $cTexto, $fl)
    })
    $t.Add_MouseEnter({ $this.Tag.H = $true; $this.Invalidate() })
    $t.Add_MouseLeave({ $this.Tag.H = $false; $this.Invalidate() })
    $t.Add_Click({ Abrir-App $this.Tag.Cual })
    $inicio.Controls.Add($t)
    return $t
}

$tarjetaPC = New-TarjetaInicio 'PC' 'PC' 'Rendimiento, juegos, limpieza y más' (Foto-Tarjeta 'pc_f.jpg' 'https://images.unsplash.com/photo-1587202372775-e229f172b9d7?w=640&q=85&fm=jpg' $ImagenPC)
$tarjetaCel = New-TarjetaInicio 'Celular' 'Celular' 'Velocidad, batería y apps (por USB)' @{ Img = (Leer-Imagen $ImagenCel); Foto = $false }

function Ubicar-Tarjetas {
    $w = $inicio.ClientSize.Width; $h = $inicio.ClientSize.Height
    $alto = [Math]::Min(560, $h - 140 - 56)
    $ancho = [int]($alto * 0.98)
    $sep = 56
    if ((2 * $ancho + $sep) -gt ($w - 80)) { $ancho = [int](($w - 80 - $sep) / 2) }
    $x = [int](($w - (2 * $ancho + $sep)) / 2)
    $y = 140 + [int](($h - 140 - 44 - $alto) / 2)
    $tarjetaPC.Bounds = New-Object System.Drawing.Rectangle($x, $y, $ancho, $alto)
    $tarjetaCel.Bounds = New-Object System.Drawing.Rectangle(($x + $ancho + $sep), $y, $ancho, $alto)
}

# ==========================================================
#   Abrir cada programa y volver a la pantalla de inicio
# ==========================================================
$script:Apps = @{}
$script:Saliendo = $false

function Salir-Todo {
    $script:Saliendo = $true
    [System.Windows.Forms.Application]::Exit()
    $script:Saliendo = $false
}

function Cambiar-Ventana($de, $a) {
    if ($de.WindowState -eq 'Maximized') {
        $a.WindowState = 'Maximized'
    } else {
        # cada pantalla recuerda su tamaño: el inicio chico y los programas un poco más grandes
        if ($de -eq $inicio) { $script:TamInicio = $de.Size } else { $script:TamApp = $de.Size }
        if ($a -eq $inicio) { $tam = $script:TamInicio } else { $tam = $script:TamApp }
        $z = [System.Windows.Forms.Screen]::FromControl($de).WorkingArea
        $cx = $de.Left + [int]($de.Width / 2); $cy = $de.Top + [int]($de.Height / 2)
        $x = [Math]::Max($z.Left, [Math]::Min($cx - [int]($tam.Width / 2), $z.Right - $tam.Width))
        $y = [Math]::Max($z.Top, [Math]::Min($cy - [int]($tam.Height / 2), $z.Bottom - $tam.Height))
        $a.WindowState = 'Normal'
        $a.Bounds = New-Object System.Drawing.Rectangle($x, $y, $tam.Width, $tam.Height)
    }
    # La ventana se arma invisible y aparece recién cuando está lista (sin cuadros a medio dibujar)
    $a.Opacity = 0
    $a.Show()
    $a.Refresh()
    [System.Windows.Forms.Application]::DoEvents()
    $a.Opacity = 1
    $a.Activate()
    $de.Hide()
}

$script:Volver = {
    foreach ($f in @($script:Apps.Values)) {
        if ($f.Visible) { Cambiar-Ventana $f $script:inicio; break }
    }
    $script:tarjetaPC.Tag.H = $false; $script:tarjetaCel.Tag.H = $false
    $script:tarjetaPC.Invalidate(); $script:tarjetaCel.Invalidate()
}

function Abrir-App([string]$cual) {
    $tarjeta = $tarjetaPC; if ($cual -eq 'Celular') { $tarjeta = $tarjetaCel }
    $f = $script:Apps[$cual]
    if (-not $f) {
        $tarjeta.Tag.Cargando = $true; $tarjeta.Invalidate(); $tarjeta.Update()
        $inicio.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        try {
            $b64 = $CodigoPC; if ($cual -eq 'Celular') { $b64 = $CodigoCel }
            $codigo = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($b64))
            $mod = New-Module -Name ('OptimizadorApp' + $cual) -ScriptBlock ([scriptblock]::Create($codigo))
            $f = & $mod { $form }
            if (-not $f) { throw ('No se pudo armar la ventana de ' + $cual) }
            & $mod { param($v) $script:VolverInicio = $v } $script:Volver
            $f.StartPosition = 'Manual'
            $f.MinimumSize = $script:MinApp
            if ($icono) { $f.Icon = $icono }
            $f.Text = 'Optimizador - ' + $cual
            $f.Add_FormClosing({
                param($s, $e)
                if ($e.Cancel) { return }
                if ($e.CloseReason -eq 'UserClosing' -and -not $script:Saliendo) { $e.Cancel = $true; Salir-Todo }
            })
            $script:Apps[$cual] = $f
        } catch {
            Mostrar-Error $_
            $f = $null
        } finally {
            $inicio.Cursor = [System.Windows.Forms.Cursors]::Default
            $tarjeta.Tag.Cargando = $false; $tarjeta.Invalidate()
        }
        if (-not $f) { return }
    }
    Cambiar-Ventana $inicio $f
}


# ==========================================================
#   Actualizaciones: se buscan solas en GitHub (EvolucionAAR/optimizador)
# ==========================================================
$VersionApp = '##VERSION##'
$RepoApp = 'EvolucionAAR/optimizador'
function Raw-Repo([string]$archivo) { return 'https://raw.githubusercontent.com/' + $RepoApp + '/main/' + $archivo + '?t=' + [DateTime]::UtcNow.Ticks }
function Es-MasNueva([string]$v) {
    $a = @($v.Split('.') | ForEach-Object { [int]$_ }); $b = @($VersionApp.Split('.') | ForEach-Object { [int]$_ })
    for ($i = 0; $i -lt 3; $i++) { if ($a[$i] -ne $b[$i]) { return ($a[$i] -gt $b[$i]) } }
    return $false
}
# limpiar lo que quedó de una actualización anterior
try { if ($env:OPTPC_EXE) { $viejo = [IO.Path]::ChangeExtension($env:OPTPC_EXE, '.viejo.exe'); if (Test-Path -LiteralPath $viejo) { Remove-Item -LiteralPath $viejo -Force -ErrorAction SilentlyContinue } } } catch {}

$script:Upd = @{ Estado = ''; Nueva = $null; Novedades = ''; Tarea = $null; Paso = '' }
$fChico = New-Object System.Drawing.Font('Segoe UI', 10)
$fChicoN = New-Object System.Drawing.Font('Segoe UI Semibold', 10)

# Barra de abajo: versión y botón de actualizar
$barraUpd = New-Object System.Windows.Forms.Panel
$barraUpd.Height = 44
$barraUpd.Dock = 'Bottom'
$barraUpd.BackColor = [System.Drawing.Color]::Transparent
$barraUpd.Cursor = [System.Windows.Forms.Cursors]::Default
Doble-Buffer $barraUpd
$barraUpd.Tag = @{ H = $false; R = (New-Object System.Drawing.Rectangle(0, 0, 0, 0)) }
$barraUpd.Add_Paint({
    param($s, $e)
    $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
    $fl = [System.Windows.Forms.TextFormatFlags]'VerticalCenter, Left, NoPrefix'
    $txt = 'Versión ' + $VersionApp
    if ($script:Upd.Estado) { $txt = $txt + '   ·   ' + $script:Upd.Estado }
    [System.Windows.Forms.TextRenderer]::DrawText($g, $txt, $fChico, (New-Object System.Drawing.Rectangle(24, 0, ($s.Width - 260), $s.Height)), $cTexto2, $fl)
    $et = 'Buscar actualizaciones'
    if ($script:Upd.Nueva) { $et = 'Actualizar a la ' + $script:Upd.Nueva }
    if ($script:Upd.Paso) { $et = $script:Upd.Paso }
    $w = [System.Windows.Forms.TextRenderer]::MeasureText($et, $fChicoN).Width + 34
    $r = New-Object System.Drawing.Rectangle(($s.Width - $w - 24), 6, $w, 32)
    $s.Tag.R = $r
    $ruta = Ruta-Redonda $r.X $r.Y $r.Width $r.Height 16
    if ($script:Upd.Nueva -or $s.Tag.H) { $cb = $cAcento } else { $cb = $cBoton }
    $pb = New-Object System.Drawing.SolidBrush($cb); $g.FillPath($pb, $ruta); $pb.Dispose()
    $pe = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(120, 156, 200, 255), 1); $g.DrawPath($pe, $ruta); $pe.Dispose(); $ruta.Dispose()
    [System.Windows.Forms.TextRenderer]::DrawText($g, $et, $fChicoN, $r, $cTexto, [System.Windows.Forms.TextFormatFlags]'VerticalCenter, HorizontalCenter, NoPrefix')
})
$barraUpd.Add_MouseMove({
    param($s, $e)
    $h = $s.Tag.R.Contains($e.Location)
    if ($h -ne $s.Tag.H) { $s.Tag.H = $h; $s.Invalidate() }
    if ($h) { $s.Cursor = [System.Windows.Forms.Cursors]::Hand } else { $s.Cursor = [System.Windows.Forms.Cursors]::Default }
})
$barraUpd.Add_MouseLeave({ $this.Tag.H = $false; $this.Invalidate() })
$barraUpd.Add_MouseClick({
    param($s, $e)
    if (-not $s.Tag.R.Contains($e.Location) -or $script:Upd.Tarea) { return }
    if ($script:Upd.Nueva) { Instalar-Actualizacion } else { Buscar-Actualizacion $true }
})
$inicio.Controls.Add($barraUpd)

$relojUpd = New-Object System.Windows.Forms.Timer
$relojUpd.Interval = 300
$relojUpd.Add_Tick({
    $t = $script:Upd.Tarea
    if (-not $t -or -not $t.T.IsCompleted) { return }
    $script:Upd.Tarea = $null; $relojUpd.Stop()
    try {
        if ($t.T.IsFaulted) { throw 'error' }
        if ($t.Tipo -eq 'version') {
            $v = ([string]$t.T.Result).Trim()
            if ($v -notmatch '^\d+\.\d+\.\d+$') { throw 'version' }
            if (Es-MasNueva $v) {
                $script:Upd.Nueva = $v; $script:Upd.Estado = 'Hay una versión nueva'
                $wc = New-Object System.Net.WebClient; $wc.Encoding = [System.Text.Encoding]::UTF8
                $wc.Headers.Add('User-Agent', 'Optimizador')
                $script:Upd.Tarea = @{ Tipo = 'novedades'; T = $wc.DownloadStringTaskAsync((Raw-Repo 'novedades.txt')) }
                $relojUpd.Start()
            } else {
                $script:Upd.Nueva = $null
                if ($t.Manual) { $script:Upd.Estado = 'Estás usando la última versión' } else { $script:Upd.Estado = '' }
            }
        } elseif ($t.Tipo -eq 'novedades') {
            $script:Upd.Novedades = ([string]$t.T.Result).Trim()
            $lin = @($script:Upd.Novedades -split "`n" | Where-Object { $_.Trim() })
            if ($lin.Count -gt 0) { $script:Upd.Estado = 'Novedad: ' + $lin[0].Trim().TrimStart('-', '•', ' ') }
        } elseif ($t.Tipo -eq 'descarga') {
            $nuevo = $t.Archivo
            if ((Get-Item -LiteralPath $nuevo).Length -lt 500000) { Remove-Item -LiteralPath $nuevo -Force; throw 'incompleta' }
            $exe = $env:OPTPC_EXE
            $viejo = [IO.Path]::ChangeExtension($exe, '.viejo.exe')
            if (Test-Path -LiteralPath $viejo) { Remove-Item -LiteralPath $viejo -Force }
            Move-Item -LiteralPath $exe -Destination $viejo -Force
            Move-Item -LiteralPath $nuevo -Destination $exe -Force
            try { [IO.File]::WriteAllText($script:FlagUpd, (Get-Date).ToString('o')) } catch {}
            Start-Process -FilePath $exe
            Start-Sleep -Milliseconds 400
            try { if ($script:Mutex) { $script:Mutex.ReleaseMutex() } } catch {}
            [System.Environment]::Exit(0)
        }
    } catch {
        if ($t.Tipo -eq 'descarga') { $script:Upd.Estado = 'No se pudo actualizar. Probá de nuevo más tarde.' }
        elseif ($t.Manual) { $script:Upd.Estado = 'No se pudo buscar (¿sin internet?)' }
    }
    $script:Upd.Paso = ''
    $barraUpd.Invalidate()
})

function Buscar-Actualizacion([bool]$manual) {
    if ($script:Upd.Tarea) { return }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $wc = New-Object System.Net.WebClient
        $wc.Headers.Add('User-Agent', 'Optimizador'); $wc.Headers.Add('Cache-Control', 'no-cache')
        $script:Upd.Tarea = @{ Tipo = 'version'; Manual = $manual; T = $wc.DownloadStringTaskAsync((Raw-Repo 'version.txt')) }
        if ($manual) { $script:Upd.Paso = 'Buscando...' }
        $barraUpd.Invalidate()
        $relojUpd.Start()
    } catch {}
}
function Instalar-Actualizacion {
    if (-not $env:OPTPC_EXE -or -not (Test-Path -LiteralPath $env:OPTPC_EXE)) { $script:Upd.Estado = 'Abrí el programa desde el .exe para actualizar'; $barraUpd.Invalidate(); return }
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $nuevo = [IO.Path]::ChangeExtension($env:OPTPC_EXE, '.nuevo.exe')
        $wc = New-Object System.Net.WebClient
        $wc.Headers.Add('User-Agent', 'Optimizador')
        $script:Upd.Tarea = @{ Tipo = 'descarga'; Archivo = $nuevo; T = $wc.DownloadFileTaskAsync((Raw-Repo 'Optimizador.exe'), $nuevo) }
        $script:Upd.Paso = 'Descargando...'
        $barraUpd.Invalidate()
        $relojUpd.Start()
    } catch {}
}

$inicio.Add_FormClosing({
    param($s, $e)
    if ($e.CloseReason -eq 'UserClosing' -and -not $script:Saliendo) { $e.Cancel = $true; Salir-Todo }
})
$inicio.Add_Shown({
    Ubicar-Tarjetas
    $espera = New-Object System.Windows.Forms.Timer
    $espera.Interval = 2500
    $espera.Add_Tick({ $this.Stop(); Buscar-Actualizacion $false })
    $espera.Start()
})

Ubicar-Tarjetas
[System.Windows.Forms.Application]::Run($inicio)
