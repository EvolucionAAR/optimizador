# ==========================================================
#   OPTIMIZADOR DE CELULAR
#   Va en la carpeta "platform-tools" junto a adb.exe
# ==========================================================

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

# --- Dónde está adb.exe (la carpeta "platform-tools") ---
$CarpetaAdbGuardada = [System.IO.Path]::Combine([Environment]::GetFolderPath('ApplicationData'), 'OptimizadorCelular', 'carpeta_adb.txt')
function Buscar-Adb([bool]$aFondo) {
    $lista = New-Object System.Collections.ArrayList
    if (Test-Path -LiteralPath $CarpetaAdbGuardada) { try { $g = ([System.IO.File]::ReadAllText($CarpetaAdbGuardada)).Trim(); if ($g) { [void]$lista.Add($g) } } catch {} }
    $u = $env:USERPROFILE
    foreach ($x in @("$u\Downloads\platform-tools", "$u\Descargas\platform-tools", "$u\Desktop\platform-tools", "$u\Documents\platform-tools",
                     "$env:OneDrive\Desktop\platform-tools", "$env:OneDrive\Escritorio\platform-tools", "$env:OneDrive\Documents\platform-tools",
                     "$env:LOCALAPPDATA\Android\Sdk\platform-tools", 'C:\platform-tools', 'D:\platform-tools', 'C:\adb', 'D:\adb')) { [void]$lista.Add($x) }
    foreach ($x in $lista) { if ($x -and (Test-Path -LiteralPath (Join-Path $x 'adb.exe'))) { return $x } }
    if (-not $aFondo) { return $null }
    $saltear = @('Windows', 'Program Files', 'Program Files (x86)', 'ProgramData', '$Recycle.Bin', 'System Volume Information', 'Recovery', 'PerfLogs', 'AppData')
    $raices = New-Object System.Collections.ArrayList
    foreach ($r in @("$u\Downloads", "$u\Desktop", "$u\Documents", "$u\OneDrive")) { if (Test-Path -LiteralPath $r) { [void]$raices.Add($r) } }
    foreach ($d in @('C:\', 'D:\', 'E:\')) {
        if (-not (Test-Path -LiteralPath $d)) { continue }
        foreach ($h in @(Get-ChildItem -LiteralPath $d -Directory -ErrorAction SilentlyContinue)) { if ($saltear -notcontains $h.Name -and $h.FullName -ne 'C:\Users') { [void]$raices.Add($h.FullName) } }
    }
    foreach ($r in $raices) {
        $f = Get-ChildItem -LiteralPath $r -Filter 'adb.exe' -Recurse -Depth 3 -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($f) { return $f.DirectoryName }
    }
    return $null
}
function Poner-CarpetaAdb([string]$x) {
    $script:Base = $x
    $script:AdbPath = Join-Path $x 'adb.exe'
    try {
        $d = Split-Path -Parent $CarpetaAdbGuardada
        if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
        [System.IO.File]::WriteAllText($CarpetaAdbGuardada, $x)
    } catch {}
}
$Base = Buscar-Adb $false
if ($Base) { $AdbPath = Join-Path $Base 'adb.exe' } else { $Base = ''; $AdbPath = 'adb-no-encontrado.exe' }

$Sync = [hashtable]::Synchronized(@{})
$Sync.Cola = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$Sync.Progreso = -1
$Sync.Paso = ''
$Sync.Ocupado = $false
$Sync.Datos = $null

# ==========================================================
#   Funciones que usan la ventana y las tareas
# ==========================================================
$Ayudantes = {
    function Log([string]$t) { $Sync.Cola.Enqueue($t) }

    # Ejecuta adb. Si recibe -Total, cada línea que devuelve el celular avanza la barra.
    # Si el celular responde una línea "TOTAL=n", se usa n como total.
    function Ejecutar([string]$argumentos, [switch]$EnVivo, [int]$Total = 0, [double]$Desde = 0, [double]$Hasta = 0) {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $AdbPath
        $psi.Arguments = $argumentos
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
        $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
        $lineas = New-Object 'System.Collections.Generic.List[string]'
        try { $proc = [System.Diagnostics.Process]::Start($psi) } catch { $lineas.Add('error: ' + $_.Exception.Message); return ,$lineas }
        $errTask = $proc.StandardError.ReadToEndAsync()
        $cuenta = 0
        while ($null -ne ($l = $proc.StandardOutput.ReadLine())) {
            if ($l -eq '') { continue }
            if ($l -match '^TOTAL=(\d+)$') { $Total = [int]$matches[1]; continue }
            $lineas.Add($l)
            if ($EnVivo) { Log ('   ' + $l) }
            if ($Total -gt 0) {
                $cuenta++
                $Sync.Progreso = $Desde + ($Hasta - $Desde) * [Math]::Min(1, $cuenta / $Total)
            }
        }
        $proc.WaitForExit()
        $e = $errTask.Result
        if ($e) { foreach ($x in ($e -split "`r?`n")) { if ($x.Trim()) { $lineas.Add($x) } } }
        return ,$lineas
    }

    # Manda un pequeño programa al celular y lo ejecuta
    function Script([string]$codigo, [switch]$EnVivo, [int]$Total = 0, [double]$Desde = 0, [double]$Hasta = 0) {
        $id = [guid]::NewGuid().ToString('N').Substring(0, 10)
        $tmp = [System.IO.Path]::Combine($env:TEMP, ('optimizador_' + $id + '.sh'))
        $remoto = '/data/local/tmp/opt_' + $id + '.sh'
        $codigo = ($codigo -replace "`r`n", "`n") + "`nrm -f " + $remoto + "`n"
        [System.IO.File]::WriteAllText($tmp, $codigo, (New-Object System.Text.UTF8Encoding($false)))
        $null = Ejecutar ('push "' + $tmp + '" ' + $remoto)
        Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue
        $r = Ejecutar ('shell sh ' + $remoto) -EnVivo:$EnVivo -Total $Total -Desde $Desde -Hasta $Hasta
        return ,$r
    }

    function SinTildes([string]$t) {
        $n = $t.Normalize([System.Text.NormalizationForm]::FormD)
        $sb = New-Object System.Text.StringBuilder
        foreach ($c in $n.ToCharArray()) {
            if ([System.Globalization.CharUnicodeInfo]::GetUnicodeCategory($c) -ne [System.Globalization.UnicodeCategory]::NonSpacingMark) { [void]$sb.Append($c) }
        }
        return $sb.ToString()
    }

    # Aviso en la barra de notificaciones del celular
    function Notif([string]$t) {
        $t = (SinTildes $t) -replace "['""]", ''
        $null = Ejecutar ('shell cmd notification post -t Optimizador opt "' + "'" + $t + "'" + '"')
    }

    # Cambia el paso actual (se ve grande en la pantalla, en el registro y en el celular)
    function Paso([string]$t, $pct = $null) {
        $Sync.Paso = $t
        if ($null -ne $pct) { $Sync.Progreso = [double]$pct }
        Log $t
        Notif $t
    }

    function Tamano([double]$b) {
        if ($b -ge 1GB) { return ('{0:N1} GB' -f ($b / 1GB)) }
        if ($b -ge 1MB) { return ('{0:N0} MB' -f ($b / 1MB)) }
        return ('{0:N0} KB' -f ($b / 1KB))
    }

    function Estado([switch]$SinLog) {
        $r = Script @'
m=$(grep MemAvailable /proc/meminfo | tr -s ' ' | cut -d' ' -f2)
echo "MEM=$((m/1024))"
echo "ESP=$(df -h /data | tail -1 | tr -s ' ' | cut -d' ' -f4)"
echo "ANIM=$(settings get global window_animation_scale)"
echo "BAT=$(dumpsys battery | grep level | head -1 | tr -d ' ' | cut -d: -f2)"
echo "TEMP=$(dumpsys battery | grep temperature | head -1 | tr -d ' ' | cut -d: -f2)"
echo "ESPK=$(df -k /data | tail -1 | tr -s ' ' | cut -d' ' -f4)"
echo "ZEN=$(settings get global zen_mode)"
echo "DNSM=$(settings get global private_dns_mode)"
echo "DNSS=$(settings get global private_dns_specifier)"
echo "BLUR=$(settings get global disable_window_blurs)"
echo "NOCHE=$(cmd uimode night 2>/dev/null | cut -d: -f2 | tr -d ' ')"
echo "PEAK=$(settings get system peak_refresh_rate)"
echo "MINR=$(settings get system min_refresh_rate)"
echo "WSCAN=$(settings get global wifi_scan_always_enabled)"
echo "BSCAN=$(settings get global ble_scan_always_enabled)"
t=/data/local/tmp
[ -f $t/opt_juego.txt ] && [ "$(cat $t/opt_juego.txt)" = "$(cat /proc/sys/kernel/random/boot_id)" ] && echo "JUEGO=1"
[ -f $t/opt_fondo.txt ] && echo "FONDO=$(grep -c . $t/opt_fondo.txt)"
[ -f $t/opt_pausa.txt ] && echo "PAUSA=$(grep -c . $t/opt_pausa.txt)"
[ -f $t/opt_wake.txt ] && echo "WAKE=$(grep -c . $t/opt_wake.txt)"
[ -f $t/opt_concentracion.txt ] && echo "CONC=1"
echo "TOUT=$(settings get system screen_off_timeout)"
[ -f $t/opt_tiempo.txt ] && echo "TOUT0=$(cat $t/opt_tiempo.txt)"
echo "FDARK=$(getprop debug.hwui.force_dark)"
'@
        $d = @{ MEM = '?'; ESP = '?'; ANIM = '1'; BAT = '?'; TEMP = '' }
        foreach ($l in $r) { if ($l -match '^(\w+)=(.*)$') { $d[$matches[1]] = $matches[2].Trim() } }
        if (-not $d.ANIM -or $d.ANIM -eq 'null') { $d.ANIM = '1' }
        $d.ESP = ($d.ESP -replace 'G$', ' GB') -replace 'M$', ' MB'
        if ($d.MEM -match '^\d+$') { $d.MEMT = Tamano ([double]$d.MEM * 1MB) } else { $d.MEMT = '?' }
        if ($d.TEMP -match '^\d+$') { $d.TEMPC = [string][int]([int]$d.TEMP / 10) } else { $d.TEMPC = '' }
        if (-not $SinLog) {
            Log ('   Memoria libre: ' + $d.MEMT)
            Log ('   Espacio libre: ' + $d.ESP)
            Log ('   Velocidad de animaciones: ' + $d.ANIM + '  (1 = normal, 0.5 = el doble de rápido, 0 = sin animaciones)')
            Log ('   Batería: ' + $d.BAT + '%')
        }
        return $d
    }

    function Animaciones([string]$v) {
        foreach ($k in 'window_animation_scale', 'transition_animation_scale', 'animator_duration_scale') {
            $null = Ejecutar ('shell settings put global ' + $k + ' ' + $v)
        }
    }

    function CerrarApps([double]$desde, [double]$hasta) {
        $null = Script -EnVivo -Desde $desde -Hasta $hasta @'
lista=$(pm list packages -3 | cut -d: -f2 | grep -viE 'whatsapp|telegram|orca|signal|swiftkey|keyboard|inputmethod|launcher|clock|alarm')
echo "TOTAL=$(echo "$lista" | grep -c .)"
n=0
for p in $lista; do
  echo "Cerrando: $p"
  am force-stop "$p"
  n=$((n+1))
done
echo "Apps cerradas: $n"
'@
    }

    function CompilarApps([string]$modo, [double]$desde, [double]$hasta) {
        $tot = (Ejecutar 'shell pm list packages').Count
        $null = Ejecutar ('shell cmd package compile -m ' + $modo + ' -a') -EnVivo -Total $tot -Desde $desde -Hasta $hasta
    }

    # Guarda cómo estaba el celular ANTES de cambiar algo, para poder volver atrás
    function GuardarOriginal {
        $null = Script @'
f=/data/local/tmp/opt_original.txt
if [ ! -f $f ]; then
  echo "peak=$(settings get system peak_refresh_rate)" > $f
  echo "min=$(settings get system min_refresh_rate)" >> $f
  echo "mode=$(settings get secure refresh_rate_mode)" >> $f
  echo "wifi=$(settings get global wifi_scan_always_enabled)" >> $f
  echo "ble=$(settings get global ble_scan_always_enabled)" >> $f
  echo "blur=$(settings get global disable_window_blurs)" >> $f
  echo "night=$(cmd uimode night | cut -d: -f2 | tr -d ' ')" >> $f
fi
'@
    }

    $NombresConocidos = @{
        'com.whatsapp' = 'WhatsApp'; 'com.whatsapp.w4b' = 'WhatsApp Business'; 'org.telegram.messenger' = 'Telegram'
        'com.facebook.katana' = 'Facebook'; 'com.facebook.orca' = 'Messenger'; 'com.facebook.lite' = 'Facebook Lite'
        'com.instagram.android' = 'Instagram'; 'com.zhiliaoapp.musically' = 'TikTok'; 'com.spotify.music' = 'Spotify'
        'com.netflix.mediaclient' = 'Netflix'; 'com.twitter.android' = 'X (Twitter)'; 'com.snapchat.android' = 'Snapchat'
        'com.mercadolibre' = 'Mercado Libre'; 'com.mercadopago.wallet' = 'Mercado Pago'; 'com.discord' = 'Discord'
        'com.ubercab' = 'Uber'; 'com.disney.disneyplus' = 'Disney+'; 'com.amazon.avod.thirdpartyclient' = 'Prime Video'
        'com.pinterest' = 'Pinterest'; 'com.reddit.frontpage' = 'Reddit'; 'tv.twitch.android.app' = 'Twitch'
        'org.thoughtcrime.securesms' = 'Signal'; 'com.microsoft.teams' = 'Teams'; 'us.zoom.videomeetings' = 'Zoom'
        'com.valvesoftware.android.steam.community' = 'Steam'; 'com.valvesoftware.steamlink' = 'Steam Link'
        'com.valvesoftware.android.steam.friendsui' = 'Steam Chat'; 'org.fdroid.fdroid' = 'F-Droid'
        'org.schabi.newpipe' = 'NewPipe'; 'notion.id' = 'Notion'; 'org.malwarebytes.antimalware' = 'Malwarebytes'
        'com.ss.android.ugc.trill' = 'TikTok'; 'com.android.chrome' = 'Chrome'; 'com.google.android.youtube' = 'YouTube'
        'com.google.android.gm' = 'Gmail'; 'com.google.android.apps.maps' = 'Google Maps'; 'com.shazam.android' = 'Shazam'
        'com.duolingo' = 'Duolingo'; 'com.google.android.apps.photos' = 'Google Fotos'; 'com.brave.browser' = 'Brave'
        'org.mozilla.firefox' = 'Firefox'; 'com.opera.browser' = 'Opera'; 'com.microsoft.office.outlook' = 'Outlook'
    }
    $Genericos = @('com', 'org', 'net', 'android', 'app', 'apps', 'mobile', 'www', 'co', 'io', 'me', 'tv', 'client', 'free', 'lite', 'pro', 'main', 'release', 'prod', 'ar', 'br', 'us', 'id', 'global', 'droid')

    # Arma un nombre lindo a partir del nombre interno (ej. com.valvesoftware.steamlink -> Steamlink)
    function Nombre-Lindo([string]$pk) {
        if ($NombresConocidos.ContainsKey($pk)) { return $NombresConocidos[$pk] }
        $partes = @()
        foreach ($parte in $pk.Split('.')) { if ($parte -and -not ($Genericos -contains $parte.ToLower())) { $partes += $parte } }
        if ($partes.Count -eq 0) { $partes = @($pk.Split('.')[-1]) }
        # La primera parte suele ser la empresa: si hay más, se saltea
        if ($partes.Count -ge 2) { $partes = @($partes[1..($partes.Count - 1)]) }
        if ($partes.Count -gt 2) { $partes = @($partes[0..1]) }
        $txt = ($partes | ForEach-Object { $_.Substring(0, 1).ToUpper() + $_.Substring(1) }) -join ' '
        return ($txt -replace '_', ' ')
    }
}
. $Ayudantes

# ==========================================================
#   TAREAS (se hacen en segundo plano: la ventana nunca se traba)
# ==========================================================

# ---------- Inicio ----------
$tEstado = {
    Paso 'Revisando el celular...' 50
    $d = Estado
    $d.MOD = ((Ejecutar 'shell getprop ro.product.model') -join '').Trim()
    $d.AND = ((Ejecutar 'shell getprop ro.build.version.release') -join '').Trim()
    Log ('   Modelo: ' + $d.MOD + '  -  Android ' + $d.AND)
    Log '   Apps que más memoria usan ahora:'
    $mem = Script @'
dumpsys meminfo | sed -n '/Total PSS by process/,/Total PSS by OOM/p' | grep 'K: ' | head -8
'@
    foreach ($l in $mem) {
        if ($l -match '^\s*([\d,\.]+)K:\s+(\S+)') {
            $kb = [double]($matches[1] -replace '[,\.]', '')
            Log ('      ' + $matches[2] + ' - ' + (Tamano ($kb * 1KB)))
        }
    }
    $Sync.Datos = $d
    $Sync.Paso = 'Estado actualizado'
    $Sync.Progreso = 100
}

$tRefresco = {
    $d = Estado -SinLog
    $d.MOD = ((Ejecutar 'shell getprop ro.product.model') -join '').Trim()
    $d.AND = ((Ejecutar 'shell getprop ro.build.version.release') -join '').Trim()
    $Sync.EstadoVivo = $d
    # Si NextDNS tiene que estar puesto y lo cambiaron, se vuelve a poner (mientras el celu esté conectado)
    if ($Sync.NextDnsOn -and [string]$Sync.NextHost) {
        $modo = (Ejecutar 'shell settings get global private_dns_mode') -join ''
        $esp = (Ejecutar 'shell settings get global private_dns_specifier') -join ''
        if (($modo -notmatch 'hostname') -or ($esp.Trim() -ne ([string]$Sync.NextHost).Trim())) {
            $null = Ejecutar 'shell settings put global private_dns_mode hostname'
            $null = Ejecutar ('shell settings put global private_dns_specifier ' + ([string]$Sync.NextHost).Trim())
        }
    }
}

$tCompleta = {
    Log ''
    Log '------------- ANTES -------------'
    $antes = Estado
    Paso 'Paso 1 de 6: acelerando animaciones' 2
    Animaciones '0.5'
    Paso 'Paso 2 de 6: borrando archivos temporales' 5
    $null = Ejecutar 'shell pm trim-caches 999G'
    Paso 'Paso 3 de 6: cerrando apps abiertas' 8
    CerrarApps 8 20
    Paso 'Paso 4 de 6: optimizando apps (no desconectes el cable)' 20
    CompilarApps 'speed-profile' 20 92
    Paso 'Paso 5 de 6: mantenimiento del almacenamiento' 92
    $null = Ejecutar 'shell sm idle-maint run'
    Paso 'Paso 6 de 6: revisando cómo quedó' 97
    Log '------------- DESPUÉS -------------'
    $despues = Estado
    $Sync.Datos = @{ Tipo = 'Optimización completa'; Antes = $antes; Despues = $despues }
    Paso 'Listo! Optimización completa terminada' 100
    Log 'Te recomiendo reiniciar el celular (botón "Reiniciar celular").'
}

$tRestaurarTodo = {
    Log ''
    Paso 'Volviendo todo como estaba...' 10
    Animaciones '1'
    $Sync.Progreso = 30
    $null = Script @'
f=/data/local/tmp/opt_original.txt
v() { grep "^$1=" $f | cut -d= -f2; }
r() { if [ -z "$3" ] || [ "$3" = "null" ]; then settings delete $1 $2 >/dev/null 2>&1; else settings put $1 $2 $3; fi; }
if [ -f $f ]; then
  r system peak_refresh_rate "$(v peak)"
  r system min_refresh_rate "$(v min)"
  r secure refresh_rate_mode "$(v mode)"
  r global wifi_scan_always_enabled "$(v wifi)"
  r global ble_scan_always_enabled "$(v ble)"
  r global disable_window_blurs "$(v blur)"
  n="$(v night)"
  case "$n" in yes|no|auto) cmd uimode night $n >/dev/null 2>&1;; esac
  rm -f $f
fi
t2=/data/local/tmp/opt_tiempo.txt
if [ -f $t2 ]; then x=$(cat $t2); [ -n "$x" ] && [ "$x" != "null" ] && settings put system screen_off_timeout $x; rm -f $t2; fi
setprop debug.hwui.force_dark false
g=/data/local/tmp/opt_fondo.txt
if [ -f $g ]; then
  while IFS= read -r p; do [ -n "$p" ] && cmd appops set "$p" RUN_ANY_IN_BACKGROUND allow && am set-standby-bucket "$p" active >/dev/null 2>&1; done < $g
  rm -f $g
fi
d=/data/local/tmp/opt_dns.txt
if [ -f $d ]; then
  r global private_dns_mode "$(grep '^mode=' $d | cut -d= -f2)"
  r global private_dns_specifier "$(grep '^spec=' $d | cut -d= -f2)"
  rm -f $d
fi
c=/data/local/tmp/opt_concentracion.txt
if [ -f $c ]; then
  pkill -f opt_fin_conc >/dev/null 2>&1
  for p in $(grep '^APP=' $c | cut -d= -f2); do pm unsuspend --user 0 $p >/dev/null 2>&1; done
  cmd notification set_dnd off >/dev/null 2>&1
  rm -f $c
fi
w=/data/local/tmp/opt_wake.txt
if [ -f $w ]; then
  while IFS='|' read -r p m; do [ -n "$p" ] && cmd appops set "$p" WAKE_LOCK "$m" >/dev/null 2>&1; done < $w
  rm -f $w
fi
h=/data/local/tmp/opt_pausa.txt
if [ -f $h ]; then
  while IFS='|' read -r p m; do [ -n "$p" ] && cmd appops set --uid "$p" AUTO_REVOKE_PERMISSIONS_IF_UNUSED "$m" >/dev/null 2>&1; done < $h
  rm -f $h
fi
cmd power set-fixed-performance-mode-enabled false >/dev/null 2>&1
rm -f /data/local/tmp/opt_juego.txt
'@
    Log '   Animaciones, pantalla, desenfoque, modo oscuro, búsquedas, apps en segundo plano, pausa de apps, apps que despiertan el celular, DNS, concentración y modo juego: como antes.'
    Paso 'Listo! Todo volvió a como estaba' 100
}

$tReiniciar = {
    Log ''
    Paso 'Reiniciando el celular... tarda alrededor de un minuto' 100
    $null = Ejecutar 'reboot'
}

# ---------- Velocidad ----------
$tAnim0 = { Log ''; Paso 'Apagando animaciones (todo aparece al instante)' 50; Animaciones '0'; Paso 'Listo! Sin animaciones' 100 }
$tAnim5 = { Log ''; Paso 'Acelerando animaciones' 50; Animaciones '0.5'; Paso 'Listo! Animaciones rápidas' 100 }
$tAnim1 = { Log ''; Paso 'Volviendo animaciones a la velocidad normal' 50; Animaciones '1'; Paso 'Listo! Animaciones normales' 100 }

$tCerrar = {
    Log ''
    Log 'ANTES:'
    $antes = Estado
    Paso 'Cerrando apps abiertas' 2
    CerrarApps 2 95
    Log 'DESPUÉS:'
    $despues = Estado
    $Sync.Datos = @{ Tipo = 'Cerrar apps'; Antes = $antes; Despues = $despues }
    Log 'No se cierran WhatsApp, Telegram, alarmas ni el teclado, para que te sigan llegando los mensajes.'
    Paso 'Listo! Apps cerradas' 100
}

$tOptApps = {
    Log ''
    Paso 'Optimizando apps (no desconectes el cable)' 1
    CompilarApps 'speed-profile' 1 99
    Paso 'Listo! Apps optimizadas' 100
}

$tProfunda = {
    Log ''
    Log 'Ocupa un poco más de espacio, pero las apps abren más rápido.'
    Paso 'Optimización profunda (no desconectes el cable)' 1
    CompilarApps 'speed' 1 99
    Paso 'Listo! Optimización profunda terminada' 100
}

$tMantenimiento = {
    Log ''
    Paso 'Mantenimiento del almacenamiento' 20
    $null = Ejecutar 'shell sm idle-maint run'
    $Sync.Progreso = 60
    $null = Ejecutar 'shell sm fstrim'
    Paso 'Listo! Mantenimiento terminado' 100
}

# ---------- Pantalla y juegos ----------
$tPantalla = {
    Log ''
    Paso 'Poniendo la pantalla a su máxima frecuencia' 30
    GuardarOriginal
    $r = Script @'
max=$(dumpsys display | grep -oE 'fps=[0-9]+' | cut -d= -f2 | sort -n | tail -1)
[ -z "$max" ] && max=60
echo "MAX=$max"
if [ "$max" -gt 60 ]; then
  settings put system peak_refresh_rate $max.0
  settings put system min_refresh_rate $max.0
  if [ "$(getprop ro.product.manufacturer)" = "samsung" ]; then settings put secure refresh_rate_mode 2; fi
fi
'@
    $max = 60
    foreach ($l in $r) { if ($l -match '^MAX=(\d+)') { $max = [int]$matches[1] } }
    if ($max -gt 60) {
        Log ('   La pantalla queda fija en ' + $max + ' Hz: todo se ve más suave. Gasta un poco más de batería.')
        Paso ('Listo! Pantalla a ' + $max + ' Hz') 100
    } else {
        Log '   Tu pantalla es de 60 Hz, no se puede subir más. No se cambió nada.'
        Paso 'Tu pantalla ya está al máximo (60 Hz)' 100
    }
}

$tBlur = {
    Log ''
    Paso 'Quitando efectos de desenfoque' 40
    GuardarOriginal
    $null = Ejecutar 'shell settings put global disable_window_blurs 1'
    Paso 'Listo! Desenfoque quitado' 100
}

$tJuego = {
    Log ''
    Paso 'Activando modo juego' 40
    $r = (Ejecutar 'shell cmd power set-fixed-performance-mode-enabled true') -join ' '
    if ($r -match 'rror|xception|nknown|not supported') {
        Log '   Tu celular no permite este modo. No se cambió nada.'
        Paso 'Tu celular no permite el modo juego' 100
    } else {
        Log '   El procesador trabaja parejo, sin bajones de velocidad. Puede calentarse un poco más.'
        Log '   Se apaga solo al reiniciar el celular.'
        $null = Ejecutar 'shell cat /proc/sys/kernel/random/boot_id > /data/local/tmp/opt_juego.txt'
        Paso 'Listo! Modo juego activado' 100
    }
}

$tTiempoPantalla = {
    Log ''
    $ms = [int]$Arg
    Paso 'Cambiando cuándo se apaga la pantalla' 40
    $null = Script ('t=/data/local/tmp/opt_tiempo.txt; [ -f $t ] || settings get system screen_off_timeout > $t; settings put system screen_off_timeout ' + $ms)
    if ($ms -lt 60000) { $txt = [string]($ms / 1000) + ' segundos' } else { $txt = [string]($ms / 60000) + ' minuto(s)' }
    Log ('   La pantalla se apaga a los ' + $txt + ' sin usarla.')
    Paso 'Listo! Tiempo de pantalla cambiado' 100
}
$tOscuroTodo = {
    Log ''
    Paso 'Forzando el modo oscuro en todas las apps' 40
    $null = Ejecutar 'shell setprop debug.hwui.force_dark true'
    Log '   Las apps se ponen oscuras al volver a abrirlas.'
    Log '   Se apaga solo si reiniciás el celular (lo volvés a prender desde acá).'
    Paso 'Listo! Modo oscuro forzado' 100
}
$tOscuro = {
    Log ''
    Paso 'Activando modo oscuro' 40
    GuardarOriginal
    $null = Ejecutar 'shell cmd uimode night yes'
    Log '   Descansa la vista y, en pantallas AMOLED, ahorra batería.'
    Paso 'Listo! Modo oscuro activado' 100
}

# ---------- Batería ----------
$tBusquedas = {
    Log ''
    Paso 'Apagando búsquedas de WiFi y Bluetooth en segundo plano' 40
    GuardarOriginal
    $null = Ejecutar 'shell settings put global wifi_scan_always_enabled 0'
    $null = Ejecutar 'shell settings put global ble_scan_always_enabled 0'
    Log '   El WiFi y el Bluetooth siguen funcionando normal cuando los prendés.'
    Paso 'Listo! Búsquedas de fondo apagadas' 100
}

$tBuscarFondo = {
    Log ''
    Paso 'Buscando tus apps' 1
    $r = Script -Desde 1 -Hasta 99 @'
lista=$(pm list packages -3 | cut -d: -f2 | sort)
echo "TOTAL=$(echo "$lista" | grep -c .)"
for p in $lista; do
  s=$(cmd appops get "$p" RUN_ANY_IN_BACKGROUND 2>/dev/null)
  case "$s" in *ignore*) echo "$p|R";; *) echo "$p|L";; esac
done
cmd package query-receivers --brief -a android.intent.action.BOOT_COMPLETED 2>/dev/null | grep / | tr -d ' ' | cut -d/ -f1 | sort -u | sed 's/^/B|/'
'@
    $res = New-Object System.Collections.ArrayList
    $arranca = @{}
    foreach ($l in $r) { if ($l -match '^B\|([\w\.]+)$') { $arranca[$matches[1]] = 1 } }
    foreach ($l in $r) {
        if ($l -match '^([\w\.]+)\|([RL])$') { [void]$res.Add(@{ P = $matches[1]; R = ($matches[2] -eq 'R'); A = $arranca.ContainsKey($matches[1]) }) }
    }
    $Sync.Datos = $res
    Paso ('Listo! Se encontraron ' + $res.Count + ' apps') 100
}

$tRestringir = {
    Log ''
    Paso 'Restringiendo apps en segundo plano' 1
    $i = 0
    foreach ($a in $Arg) {
        $null = Ejecutar ('shell cmd appops set ' + $a.P + ' RUN_ANY_IN_BACKGROUND ignore')
        $null = Ejecutar ('shell am set-standby-bucket ' + $a.P + ' restricted')
        $null = Script ("f=/data/local/tmp/opt_fondo.txt; touch `$f; grep -qx '" + $a.P + "' `$f || echo '" + $a.P + "' >> `$f")
        Log ('   Restringida: ' + $a.N)
        $i++
        $Sync.Progreso = 100 * $i / $Arg.Count
    }
    Paso 'Listo! Apps restringidas' 100
}

$tLiberar = {
    Log ''
    Paso 'Dejando libres las apps marcadas' 1
    $i = 0
    foreach ($a in $Arg) {
        $null = Ejecutar ('shell cmd appops set ' + $a.P + ' RUN_ANY_IN_BACKGROUND allow')
        $null = Ejecutar ('shell am set-standby-bucket ' + $a.P + ' active')
        $null = Script ("f=/data/local/tmp/opt_fondo.txt; [ -f `$f ] && grep -vx '" + $a.P + "' `$f > `$f.tmp; [ -f `$f.tmp ] && mv `$f.tmp `$f")
        Log ('   Libre: ' + $a.N)
        $i++
        $Sync.Progreso = 100 * $i / $Arg.Count
    }
    Paso 'Listo! Apps libres' 100
}

# ---------- Espacio ----------
$tEspacio = {
    Log ''
    Log 'ANTES:'
    $antes = Estado
    Paso 'Borrando archivos temporales de las apps' 40
    $null = Ejecutar 'shell pm trim-caches 999G'
    Log 'DESPUÉS:'
    $despues = Estado
    $Sync.Datos = @{ Tipo = 'Borrar temporales'; Antes = $antes; Despues = $despues }
    Log 'No se borró ninguna foto, chat ni dato tuyo.'
    Paso 'Listo! Archivos temporales borrados' 100
}

# Mover, paso 1: contar qué hay
$tCalcular = {
    Log ''
    Paso 'Buscando archivos en el celular' 0
    $plan = New-Object System.Collections.ArrayList
    [double]$total = 0
    $cant = 0
    $nCat = $Arg.Cats.Count
    $iCat = 0
    foreach ($c in $Arg.Cats) {
        foreach ($dir in $c.Dirs) {
            $r = Script ("[ -d '" + $dir + "' ] && find '" + $dir + "' -type f ! -path '*/.*' ! -path '*WhatsApp Stickers*' -exec stat -c '%s|%n' {} + 2>/dev/null")
            $archivos = New-Object System.Collections.ArrayList
            [double]$bytes = 0
            foreach ($l in $r) {
                $i = $l.IndexOf('|')
                if ($i -gt 0) {
                    [long]$n = 0
                    if ([long]::TryParse($l.Substring(0, $i), [ref]$n)) {
                        $ruta = $l.Substring($i + 1)
                        if ($ruta.StartsWith($dir)) {
                            [void]$archivos.Add(@{ T = $n; R = $ruta })
                            $bytes += $n
                        }
                    }
                }
            }
            if ($archivos.Count -gt 0) {
                [void]$plan.Add(@{ Nombre = $c.Nombre; Carpeta = $c.Carpeta; Dir = $dir; Archivos = $archivos; Bytes = $bytes })
                $total += $bytes
                $cant += $archivos.Count
                Log ('   ' + $c.Nombre + ': ' + $archivos.Count + ' archivos (' + (Tamano $bytes) + ')')
            }
        }
        $iCat++
        $Sync.Progreso = 100 * $iCat / $nCat
    }
    Log ('Total: ' + $cant + ' archivos (' + (Tamano $total) + ')')
    $Sync.Datos = @{ Plan = $plan; Total = $total; Cant = $cant }
    $Sync.Paso = 'Esperando que confirmes'
}

# Mover, paso 2: copiar, revisar y recién ahí borrar del celular
$tMover = {
    Log ''
    $plan = $Arg.Plan
    [double]$total = $Arg.Total
    if ($total -le 0) { $total = 1 }
    $raiz = [System.IO.Path]::Combine($Arg.Dest, ('Movido el ' + (Get-Date -Format 'yyyy-MM-dd HH.mm')))
    try { $null = New-Item -ItemType Directory -Path $raiz -Force -ErrorAction Stop }
    catch { Log ('No se pudo crear la carpeta en la PC: ' + $raiz); $Sync.Paso = 'No se pudo crear la carpeta'; return }

    $libre = [double]::MaxValue
    try { $libre = (New-Object System.IO.DriveInfo ([System.IO.Path]::GetPathRoot($raiz))).AvailableFreeSpace } catch {}
    if ($libre -lt ($total + 500MB)) {
        Log ('No hay suficiente espacio en la PC. Hace falta ' + (Tamano ($total + 500MB)) + ' y hay ' + (Tamano $libre) + ' libres.')
        Log 'No se movió nada. Elegí otra carpeta (por ejemplo un disco externo) o liberá espacio.'
        $Sync.Paso = 'Falta espacio en la PC: no se movió nada'
        return
    }

    Log ('Guardando en: ' + $raiz)
    [double]$hecho = 0
    $listos = New-Object 'System.Collections.Generic.List[string]'
    [double]$bytesOk = 0
    $fallados = 0
    $usados = @{}
    $Sync.Progreso = 0

    foreach ($g in $plan) {
        $nombre = $g.Carpeta
        $k = 2
        while ($usados.ContainsKey($nombre)) { $nombre = $g.Carpeta + ' ' + $k; $k++ }
        $usados[$nombre] = 1
        $destino = [System.IO.Path]::Combine($raiz, $nombre)
        $null = New-Item -ItemType Directory -Path $destino -Force

        Paso ('Copiando ' + $g.Nombre + ' (' + (Tamano $g.Bytes) + ')')

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $AdbPath
        $psi.Arguments = 'pull -a "' + $g.Dir + '" "' + $destino + '"'
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $o1 = $proc.StandardOutput.ReadToEndAsync()
        $o2 = $proc.StandardError.ReadToEndAsync()
        $ultimoAviso = -10
        while (-not $proc.WaitForExit(1000)) {
            [double]$act = 0
            try {
                foreach ($f in [System.IO.Directory]::EnumerateFiles($destino, '*', [System.IO.SearchOption]::AllDirectories)) {
                    $act += (New-Object System.IO.FileInfo $f).Length
                }
            } catch {}
            $pct = [Math]::Min(97, (97 * ($hecho + $act) / $total))
            $Sync.Progreso = $pct
            if ($pct -ge $ultimoAviso + 10) { $ultimoAviso = $pct; Notif ('Moviendo a la PC: ' + [int]$pct + ' por ciento') }
        }
        $null = $o1.Result
        $null = $o2.Result

        # Revisar archivo por archivo que haya llegado completo
        $hoja = $g.Dir.TrimEnd('/').Split('/')[-1]
        $bien = 0
        foreach ($a in $g.Archivos) {
            try {
                $rel = $a.R.Substring($g.Dir.Length).TrimStart('/') -replace '/', '\'
                $local = [System.IO.Path]::Combine($destino, $hoja, $rel)
                $fi = New-Object System.IO.FileInfo $local
                if ($fi.Exists -and $fi.Length -eq $a.T) { $listos.Add($a.R); $bien++; $bytesOk += $a.T } else { $fallados++ }
            } catch { $fallados++ }
        }
        Log ('   Revisados: ' + $bien + ' de ' + $g.Archivos.Count + ' llegaron completos.')
        $hecho += $g.Bytes
        $Sync.Progreso = [Math]::Min(97, (97 * $hecho / $total))
    }

    # Borrar del celular SOLO los que llegaron completos a la PC
    if ($listos.Count -gt 0) {
        Paso ('Liberando espacio en el celular (' + $listos.Count + ' archivos ya a salvo)') 97
        $lista = [System.IO.Path]::Combine($env:TEMP, 'optimizador_borrar.txt')
        [System.IO.File]::WriteAllText($lista, (($listos -join "`n") + "`n"), (New-Object System.Text.UTF8Encoding($false)))
        $null = Ejecutar ('push "' + $lista + '" /data/local/tmp/borrar.txt')
        $r = Script @'
n=0
while IFS= read -r f; do
  if [ -f "$f" ]; then rm -f "$f" && n=$((n+1)); fi
done < /data/local/tmp/borrar.txt
rm -f /data/local/tmp/borrar.txt
echo "BORRADOS=$n"
'@
        $borr = '?'
        foreach ($l in $r) { if ($l -match '^BORRADOS=(\d+)') { $borr = $matches[1] } }
        Remove-Item -LiteralPath $lista -ErrorAction SilentlyContinue
        Log ('   Borrados del celular: ' + $borr)
    }

    Log ''
    Log ('LISTO. Se movieron ' + $listos.Count + ' archivos (' + (Tamano $total) + ') a la PC.')
    if ($fallados -gt 0) {
        Log ('Ojo: ' + $fallados + ' archivos no se pudieron copiar bien. Esos NO se borraron: siguen en el celular.')
    }
    $Sync.Datos = @{ Tipo = 'Mover a la PC'; Liberado = $bytesOk }
    Paso ('Listo! Se movieron ' + $listos.Count + ' archivos a la PC') 100
    Start-Process explorer.exe -ArgumentList ('"' + $raiz + '"')
}

# ---------- Pausa de apps sin uso ----------
$tBuscarPausa = {
    Log ''
    Paso 'Revisando la pausa de tus apps' 1
    $sdk = 0
    [void][int]::TryParse(((Ejecutar 'shell getprop ro.build.version.sdk') -join '').Trim(), [ref]$sdk)
    if ($sdk -lt 30) {
        $Sync.Datos = @{ Viejo = $true }
        Paso 'Tu celular no tiene esta opción (hace falta Android 11 o más nuevo)' 100
        return
    }
    $r = Script -Desde 1 -Hasta 99 @'
lista=$(pm list packages -3 | cut -d: -f2 | sort)
echo "TOTAL=$(echo "$lista" | grep -c .)"
for p in $lista; do
  s=$(cmd appops get "$p" AUTO_REVOKE_PERMISSIONS_IF_UNUSED 2>/dev/null)
  case "$s" in *ignore*) echo "$p|N";; *) echo "$p|S";; esac
done
'@
    $res = New-Object System.Collections.ArrayList
    foreach ($l in $r) {
        if ($l -match '^([\w\.]+)\|([SN])$') { [void]$res.Add(@{ P = $matches[1]; S = ($matches[2] -eq 'S') }) }
    }
    $Sync.Datos = $res
    Paso ('Listo! Se encontraron ' + $res.Count + ' apps') 100
}

# $Arg = @{ Apps = lista; Modo = 'allow' (pausa activada) o 'ignore' (pausa desactivada) }
$tPausa = {
    Log ''
    $modo = $Arg.Modo
    if ($modo -eq 'ignore') { Paso 'Desactivando la pausa en las apps marcadas' 1 } else { Paso 'Activando la pausa en las apps marcadas' 1 }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('f=/data/local/tmp/opt_pausa.txt; touch $f')
    [void]$sb.AppendLine('o=AUTO_REVOKE_PERMISSIONS_IF_UNUSED')
    [void]$sb.AppendLine('echo "TOTAL=' + $Arg.Apps.Count + '"')
    foreach ($a in $Arg.Apps) {
        $p = $a.P
        if ($p -notmatch '^[\w\.]+$') { continue }
        # Guarda cómo estaba la app la primera vez, para "Volver todo como estaba"
        [void]$sb.AppendLine('if ! grep -q "^' + $p + '|" $f; then s=$(cmd appops get ' + $p + ' $o 2>/dev/null); case "$s" in *ignore*) m=ignore;; *allow*) m=allow;; *) m=default;; esac; echo "' + $p + '|$m" >> $f; fi')
        [void]$sb.AppendLine('cmd appops set --uid ' + $p + ' $o ' + $modo + ' >/dev/null 2>&1')
        [void]$sb.AppendLine('echo "OK|' + $p + '"')
    }
    $r = Script $sb.ToString() -Desde 1 -Hasta 99
    $nombres = @{}
    foreach ($a in $Arg.Apps) { $nombres[$a.P] = $a.N }
    foreach ($l in $r) {
        if ($l -match '^OK\|(.+)$') {
            if ($modo -eq 'ignore') { Log ('   Pausa desactivada: ' + $nombres[$matches[1]]) } else { Log ('   Pausa activada: ' + $nombres[$matches[1]]) }
        }
    }
    if ($modo -eq 'ignore') { Paso 'Listo! Esas apps nunca se van a pausar' 100 } else { Paso 'Listo! Esas apps se pausan solas si no las usás' 100 }
}

# ---------- Qué gasta batería ----------
$tBateria = {
    Log ''
    Paso 'Revisando qué apps gastan más batería' 10
    $uids = @{}
    foreach ($x in (Ejecutar 'shell pm list packages -U')) {
        if ($x -match '^package:(\S+)\s+uid:([\d,]+)') {
            foreach ($u in $matches[2].Split(',')) { if (-not $uids.ContainsKey($u)) { $uids[$u] = $matches[1] } }
        }
    }
    $Sync.Progreso = 40
    $r = Ejecutar 'shell dumpsys batterystats --charged'
    $Sync.Progreso = 80
    $gasto = @{}
    $dentro = $false
    $sangria = 0
    foreach ($l in $r) {
        if (-not $dentro) {
            if ($l -match '^(\s*)Estimated power use') { $dentro = $true; $sangria = $matches[1].Length }
            continue
        }
        $esp = ($l.Length - $l.TrimStart().Length)
        if ($esp -le $sangria) { break }
        if ($l -match '^\s*(?:Uid|UID) (\S+):\s*([\d\.,]+)') {
            $id = $matches[1]
            $mah = 0.0
            [void][double]::TryParse(($matches[2] -replace ',', '.'), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$mah)
            $num = $null
            if ($id -match '^u(\d+)a(\d+)$') { $num = [string]([int]$matches[2] + 10000) }
            elseif ($id -match '^u(\d+)s(\d+)$') { $num = [string]$matches[2] }
            elseif ($id -match '^\d+$') { $num = [string]([int]$id % 100000) }
            $nombre = 'Sistema de Android'
            if ($num -and $uids.ContainsKey($num) -and [int]$num -ge 10000) { $nombre = Nombre-Lindo $uids[$num] }
            if ($gasto.ContainsKey($nombre)) { $gasto[$nombre] += $mah } else { $gasto[$nombre] = $mah }
        }
    }
    $total = 0.0
    foreach ($v in $gasto.Values) { $total += $v }
    if ($total -le 0) {
        Log '   Tu celular todavía no tiene este dato.'
        Log '   Probá de nuevo después de usarlo unas horas sin cargarlo.'
        Paso 'No hay datos de batería todavía' 100
        return
    }
    Log '   Lo que más batería gastó desde la última vez que lo cargaste:'
    $top = $gasto.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 10
    foreach ($e in $top) {
        $pct = [Math]::Round(100 * $e.Value / $total)
        if ($pct -lt 1) { continue }
        Log ('      ' + $e.Key + ' - ' + $pct + '%')
    }
    Log '   Si una app que casi no usás aparece arriba, restringila acá abajo o apagala si es de fábrica.'
    Paso 'Listo! Mirá la lista en el detalle de abajo' 100
}

# ---------- Captura de pantalla ----------
$tCaptura = {
    Log ''
    Paso 'Sacando captura de la pantalla del celular' 20
    try { $null = New-Item -ItemType Directory -Path $Arg -Force -ErrorAction Stop }
    catch { Log ('No se pudo crear la carpeta: ' + $Arg); $Sync.Paso = 'No se pudo crear la carpeta'; return }
    $local = [System.IO.Path]::Combine($Arg, ('Captura ' + (Get-Date -Format 'yyyy-MM-dd HH.mm.ss') + '.png'))
    $null = Ejecutar 'shell screencap -p /sdcard/opt_captura.png'
    $Sync.Progreso = 60
    $null = Ejecutar ('pull /sdcard/opt_captura.png "' + $local + '"')
    $null = Ejecutar 'shell rm -f /sdcard/opt_captura.png'
    if (Test-Path -LiteralPath $local) {
        Log ('   Guardada en: ' + $local)
        Paso 'Listo! Captura guardada en la PC' 100
        Start-Process explorer.exe -ArgumentList ('/select,"' + $local + '"')
    } else {
        Log '   No se pudo sacar la captura. Probá con la pantalla del celular prendida.'
        Paso 'No se pudo sacar la captura' 100
    }
}

# ---------- Salud de la batería ----------
$tSaludBat = {
    Log ''
    Paso 'Revisando la salud de la batería' 30
    $r = Script @'
echo "HEALTH=$(dumpsys battery | grep -i 'health' | head -1 | cut -d: -f2 | tr -d ' ')"
for f in cycle_count charge_full charge_full_design; do echo "$f=$(cat /sys/class/power_supply/battery/$f 2>/dev/null)"; done
echo "CYC2=$(dumpsys battery | grep -iE 'cycle' | head -1 | cut -d: -f2 | tr -d ' ')"
dumpsys batterystats | grep -iE 'learned battery capacity|^ *Capacity: ' | head -3
'@
    $d = @{}
    $diseno = 0.0; $real = 0.0
    foreach ($l in $r) {
        if ($l -match '^(\w+)=(.*)$') { $d[$matches[1]] = $matches[2].Trim() }
        if ($l -cmatch '^\s*Capacity:\s*(\d+)') { $diseno = [double]$matches[1] }
        if ($l -match 'Max learned battery capacity:\s*(\d+)') { $real = [double]$matches[1] }
    }
    $Sync.Progreso = 80
    $estados = @{ '1' = 'No se sabe'; '2' = 'Buena'; '3' = 'Muy caliente'; '4' = 'Gastada'; '5' = 'Problema de voltaje'; '6' = 'Falla'; '7' = 'Muy fría' }
    $h = [string]$d['HEALTH']
    if ($estados.ContainsKey($h)) { $h = $estados[$h] } elseif ($h -match '(?i)good') { $h = 'Buena' }
    if ($h) { Log ('   Estado según el celular: ' + $h) }

    # Capacidad: cuánto carga hoy comparado con cuando era nueva
    $pct = 0
    if ($d['charge_full'] -match '^\d+$' -and $d['charge_full_design'] -match '^\d+$' -and [double]$d['charge_full_design'] -gt 0) {
        $pct = [Math]::Round(100 * [double]$d['charge_full'] / [double]$d['charge_full_design'])
    } elseif ($real -gt 0 -and $diseno -gt 0) {
        if ($real -gt 100000) { $real = $real / 1000 }
        $pct = [Math]::Round(100 * $real / $diseno)
    }
    if ($pct -gt 0 -and $pct -le 110) {
        Log ('   Capacidad: ' + [Math]::Min(100, $pct) + '% de lo que cargaba cuando era nueva')
        if ($pct -ge 80) { Log '   La batería está bien.' }
        elseif ($pct -ge 70) { Log '   La batería ya está algo gastada: dura menos que antes.' }
        else { Log '   La batería está bastante gastada: conviene cambiarla.' }
    } else {
        Log '   Tu celular no muestra la capacidad de la batería.'
    }
    $ciclos = $d['cycle_count']
    if ($ciclos -notmatch '^\d+$') { $ciclos = $d['CYC2'] }
    if ($ciclos -match '^\d+$' -and [int]$ciclos -gt 1) {
        Log ('   Cargas completas hechas: ' + $ciclos)
        Log '   Una batería suele durar bien entre 500 y 800 cargas completas.'
    }
    Paso 'Listo! Mirá el resultado en el detalle de abajo' 100
}

# ---------- Mis apps ----------
$tBuscarMisApps = {
    Log ''
    Paso 'Revisando tus apps (cuándo las usaste y cuánto ocupan)' 10
    $r = Script @'
for p in $(pm list packages -3 | cut -d: -f2); do echo "APP|$p"; done
dumpsys usagestats | grep 'lastTimeUsed=' | sed -E 's/.*package=([^ ]+).*lastTimeUsed="([^"]+)".*/USO|\1|\2/' | grep '^USO|'
dumpsys diskstats | grep -E '^(Package Names|App Sizes|App Data Sizes):'
'@
    $Sync.Progreso = 70
    $apps = New-Object System.Collections.ArrayList
    $uso = @{}
    $nombres = @(); $tam = @(); $datos = @()
    foreach ($l in $r) {
        if ($l -match '^APP\|([\w\.]+)$') { [void]$apps.Add($matches[1]); continue }
        if ($l -match '^USO\|([\w\.]+)\|(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})') {
            $f = [DateTime]::MinValue
            if ([DateTime]::TryParseExact($matches[2], 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$f)) {
                if ($f.Year -ge 2010 -and ((-not $uso.ContainsKey($matches[1])) -or $f -gt $uso[$matches[1]])) { $uso[$matches[1]] = $f }
            }
            continue
        }
        if ($l -match '^Package Names:') { $nombres = @([regex]::Matches($l, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value }) }
        elseif ($l -match '^App Sizes:\s*\[(.*)\]') { $tam = $matches[1].Split(',') }
        elseif ($l -match '^App Data Sizes:\s*\[(.*)\]') { $datos = $matches[1].Split(',') }
    }
    $peso = @{}
    for ($i = 0; $i -lt $nombres.Count; $i++) {
        [double]$b = 0; [double]$x = 0
        if ($i -lt $tam.Count) { [void][double]::TryParse($tam[$i].Trim(), [ref]$x); $b += $x }
        if ($i -lt $datos.Count) { $x = 0; [void][double]::TryParse($datos[$i].Trim(), [ref]$x); $b += $x }
        $peso[$nombres[$i]] = $b
    }
    $res = New-Object System.Collections.ArrayList
    $hoy = [DateTime]::Now
    foreach ($p in $apps) {
        $dias = -1
        if ($uso.ContainsKey($p)) { $dias = [int][Math]::Floor(($hoy - $uso[$p]).TotalDays); if ($dias -lt 0) { $dias = 0 } }
        $b = 0
        if ($peso.ContainsKey($p)) { $b = $peso[$p] }
        [void]$res.Add(@{ P = $p; N = (Nombre-Lindo $p); D = $dias; B = $b })
    }
    # Primero las que hace más tiempo que no usás (las que no tienen registro van primero)
    $orden = @($res | Sort-Object @{ Expression = { if ($_.D -lt 0) { 999999 } else { $_.D } }; Descending = $true }, @{ Expression = { $_.B }; Descending = $true })
    $Sync.Datos = $orden
    Paso ('Listo! Se encontraron ' + $orden.Count + ' apps') 100
}

$tDesinstalar = {
    Log ''
    Paso 'Desinstalando apps' 1
    $i = 0
    foreach ($a in $Arg) {
        $r = (Ejecutar ('uninstall ' + $a.P)) -join ' '
        if ($r -match 'Success') { Log ('   Desinstalada: ' + $a.N) } else { Log ('   No se pudo desinstalar: ' + $a.N) }
        $i++
        $Sync.Progreso = 100 * $i / $Arg.Count
    }
    Paso 'Listo! Apps desinstaladas' 100
}

$tInstalar = {
    Log ''
    Paso 'Instalando apps en el celular (no desconectes el cable)' 1
    Log '   Si el celular te pregunta si permitís instalar por USB, tocá "Permitir".'
    $i = 0
    foreach ($ruta in $Arg) {
        $nom = [System.IO.Path]::GetFileName($ruta)
        $Sync.Paso = 'Instalando ' + $nom
        $r = (Ejecutar ('install -r "' + $ruta + '"')) -join ' '
        if ($r -match 'Success') { Log ('   Instalada: ' + $nom) }
        else {
            Log ('   No se pudo instalar: ' + $nom)
            if ($r -match 'UPDATE_INCOMPATIBLE') { Log '      Ya tenés otra versión de esa app hecha por otro lado. Desinstalala primero.' }
            elseif ($r -match 'OLDER_SDK') { Log '      Esa app necesita un Android más nuevo que el de tu celular.' }
            elseif ($r -match 'NO_MATCHING_ABIS') { Log '      Esa app no es compatible con el procesador de tu celular.' }
            elseif ($r -match 'USER_RESTRICTED') { Log '      El celular no dejó instalar. Activá "Instalar vía USB" en las Opciones de desarrollador.' }
            elseif ($r -match 'INSUFFICIENT_STORAGE') { Log '      No hay espacio suficiente en el celular.' }
        }
        $i++
        $Sync.Progreso = 100 * $i / $Arg.Count
    }
    Paso 'Listo! Instalación terminada' 100
}

# ---------- Bloqueo (Telegram + filtro de adultos) ----------
$tBloqEstado = {
    $modo = (Ejecutar 'shell settings get global private_dns_mode') -join ''
    $esp = (Ejecutar 'shell settings get global private_dns_specifier') -join ''
    $filtro = (($modo -match 'hostname') -and ($esp -match 'nextdns'))
    $tg = (Ejecutar 'shell pm list packages org.telegram') -join ' '
    $hayTg = ($tg -match 'package:')
    $Sync.Datos = @{ Filtro = $filtro; Telegram = $hayTg }
}
$tBloqAdultos = {
    Log ''
    if ($Arg.On) {
        $h = ([string]$Arg.Host).Trim()
        if (-not $h) { $h = '52a4d6.dns.nextdns.io' }
        Paso 'Poniendo NextDNS en el celular' 40
        $null = Ejecutar 'shell settings put global private_dns_mode hostname'
        $null = Ejecutar ('shell settings put global private_dns_specifier ' + $h)
        Log ('   NextDNS activado en el celular (' + $h + ').')
        Log '   Bloquea lo que configuraste (porno, Telegram, apuestas) en WiFi y datos.'
        Log '   Mientras el celu esté conectado a la PC, si lo sacás se vuelve a poner solo.'
        Paso 'Listo! NextDNS puesto en el celular' 100
    } else {
        Paso 'Sacando NextDNS del celular' 40
        $null = Ejecutar 'shell settings put global private_dns_mode opportunistic'
        Log '   NextDNS desactivado en el celular.'
        Paso 'Listo! NextDNS sacado' 100
    }
}
$tSacarTelegram = {
    Log ''
    Paso 'Sacando Telegram del celular' 20
    $pkgs = @('org.telegram.messenger', 'org.telegram.messenger.web', 'org.telegram.plus', 'org.thunderdog.challegram', 'nekox.messenger', 'org.telegram.messenger.beta', 'tw.nekomimi.nekogram', 'org.telegram.biftogram')
    $saco = 0; $i = 0
    foreach ($p in $pkgs) {
        $i++; $Sync.Progreso = 20 + 70 * $i / $pkgs.Count
        $r = (Ejecutar ('uninstall ' + $p)) -join ' '
        if ($r -match 'Success') { $saco++; Log ('   Sacada: ' + $p) }
    }
    if ($saco -eq 0) { Log '   No encontré Telegram instalado (quizá ya no estaba).' }
    Paso ('Listo! Telegram fuera del celular (' + $saco + ')') 100
}

# ---------- Pasar archivos de la PC al celular ----------
# $Arg = @{ Rutas = lista de archivos o carpetas; Dest = carpeta del celular }
$tPasar = {
    Log ''
    Paso 'Revisando los archivos' 0
    $items = New-Object System.Collections.ArrayList
    [double]$total = 0
    foreach ($r in $Arg.Rutas) {
        if (Test-Path -LiteralPath $r -PathType Container) {
            [double]$b = 0
            try { foreach ($f in [System.IO.Directory]::EnumerateFiles($r, '*', [System.IO.SearchOption]::AllDirectories)) { $b += (New-Object System.IO.FileInfo $f).Length } } catch {}
            [void]$items.Add(@{ R = $r; B = $b; Carpeta = $true })
            $total += $b
        } elseif (Test-Path -LiteralPath $r -PathType Leaf) {
            $b = (Get-Item -LiteralPath $r).Length
            [void]$items.Add(@{ R = $r; B = [double]$b; Carpeta = $false })
            $total += $b
        }
    }
    if ($items.Count -eq 0) { Paso 'No había nada para pasar' 100; return }
    Log ('   ' + $items.Count + ' cosas para pasar (' + (Tamano $total) + ')')

    # ¿Entra en el celular?
    [double]$libre = -1
    foreach ($l in (Ejecutar 'shell df -k /sdcard')) {
        $c = ($l -split '\s+')
        if ($c.Count -ge 4 -and $c[3] -match '^\d+$') { $libre = [double]$c[3] * 1KB }
    }
    if ($libre -ge 0 -and $total -gt ($libre - 200MB)) {
        Log ('   No hay lugar en el celular. Hace falta ' + (Tamano ($total + 200MB)) + ' y hay ' + (Tamano ([Math]::Max(0, $libre))) + ' libres.')
        Paso 'No hay lugar en el celular: no se pasó nada' 100
        return
    }

    $dest = $Arg.Dest
    $null = Ejecutar ('shell mkdir -p ' + $dest)
    if ($total -le 0) { $total = 1 }
    [double]$hecho = 0
    $ok = 0
    foreach ($it in $items) {
        $nombre = [System.IO.Path]::GetFileName($it.R.TrimEnd('\'))
        $remoto = $dest + '/' + $nombre
        $citado = '"' + "'" + ($remoto -replace "'", "'\''") + "'" + '"'
        Paso ('Pasando ' + $nombre + ' (' + (Tamano $it.B) + ')')
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $AdbPath
        $psi.Arguments = 'push "' + $it.R.TrimEnd('\') + '" "' + $dest + '/"'
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $proc = [System.Diagnostics.Process]::Start($psi)
        $o1 = $proc.StandardOutput.ReadToEndAsync()
        $o2 = $proc.StandardError.ReadToEndAsync()
        while (-not $proc.WaitForExit(1000)) {
            [double]$act = 0
            if ($it.Carpeta) {
                $x = ((Ejecutar ('shell du -sk ' + $citado)) -join ' ')
                if ($x -match '^(\d+)') { $act = [double]$matches[1] * 1KB }
            } else {
                $x = ((Ejecutar ('shell stat -c %s ' + $citado)) -join ' ')
                if ($x -match '^(\d+)') { $act = [double]$matches[1] }
            }
            $Sync.Progreso = [Math]::Min(99, 99 * ($hecho + [Math]::Min($act, $it.B)) / $total)
        }
        $salida = $o1.Result + ' ' + $o2.Result
        if ($salida -match 'pushed' -and $salida -notmatch 'error|failed') {
            $ok++
            Log ('   Listo: ' + $nombre)
            if (-not $it.Carpeta) { $null = Ejecutar ('shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d ' + '"' + "'file://" + ($remoto -replace "'", "'\''") + "'" + '"') }
        } else {
            Log ('   No se pudo pasar: ' + $nombre)
        }
        $hecho += $it.B
        $Sync.Progreso = [Math]::Min(99, 99 * $hecho / $total)
    }
    Log ('   Quedaron en la carpeta del celular: ' + $dest.Replace('/sdcard/', ''))
    Paso ('Listo! Se pasaron ' + $ok + ' de ' + $items.Count + ' al celular') 100
}

# ---------- Grabar la pantalla ----------
$tGrabar = {
    Log ''
    Paso 'Grabando la pantalla del celular... tocá "Detener grabación" para terminar' 0
    Log '   Se graba hasta 3 minutos como máximo. El sonido no se graba.'
    try { $null = New-Item -ItemType Directory -Path $Arg -Force -ErrorAction Stop }
    catch { Log ('No se pudo crear la carpeta: ' + $Arg); $Sync.Paso = 'No se pudo crear la carpeta'; return }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $AdbPath
    $psi.Arguments = 'shell screenrecord --time-limit 180 /sdcard/opt_grabacion.mp4'
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $proc = [System.Diagnostics.Process]::Start($psi)
    $o1 = $proc.StandardOutput.ReadToEndAsync()
    $o2 = $proc.StandardError.ReadToEndAsync()
    $t0 = [DateTime]::Now
    while (-not $proc.WaitForExit(500)) {
        $Sync.Progreso = [Math]::Min(99, 100 * ([DateTime]::Now - $t0).TotalSeconds / 180)
    }
    $null = $o1.Result; $null = $o2.Result
    Start-Sleep -Seconds 1
    Paso 'Guardando el video en la PC' 99
    $local = [System.IO.Path]::Combine($Arg, ('Grabacion ' + (Get-Date -Format 'yyyy-MM-dd HH.mm.ss') + '.mp4'))
    $null = Ejecutar ('pull /sdcard/opt_grabacion.mp4 "' + $local + '"')
    $null = Ejecutar 'shell rm -f /sdcard/opt_grabacion.mp4'
    if ((Test-Path -LiteralPath $local) -and (Get-Item -LiteralPath $local).Length -gt 0) {
        Log ('   Guardado en: ' + $local)
        Paso 'Listo! Video guardado en la PC' 100
        Start-Process explorer.exe -ArgumentList ('/select,"' + $local + '"')
    } else {
        Log '   No se pudo grabar. Algunos celulares no lo permiten, o la pantalla estaba apagada.'
        Paso 'No se pudo grabar la pantalla' 100
    }
}

# ---------- Conectar sin cable ----------
$tWifi = {
    Log ''
    Paso 'Preparando la conexión sin cable' 10
    $r = (Ejecutar 'shell ip -f inet addr show wlan0') -join ' '
    if ($r -notmatch 'inet (\d+\.\d+\.\d+\.\d+)') {
        Log '   El celular no está conectado a ningún WiFi.'
        Log '   Conectalo al mismo WiFi que la PC y probá de nuevo.'
        Paso 'Falta conectar el celular al WiFi' 100
        return
    }
    $ip = $matches[1]
    $null = Ejecutar 'tcpip 5555'
    $Sync.Progreso = 40
    Start-Sleep -Seconds 3
    $ok = $false
    for ($i = 0; $i -lt 4; $i++) {
        $c = (Ejecutar ('connect ' + $ip + ':5555')) -join ' '
        if ($c -match 'connected to') { $ok = $true; break }
        $Sync.Progreso = 50 + 10 * $i
        Start-Sleep -Seconds 2
    }
    if ($ok) {
        $Sync.Wifi = $ip + ':5555'
        Log '   Ya podés desconectar el cable.'
        Log '   El celular y la PC tienen que seguir en el mismo WiFi.'
        Log '   Si reiniciás el celular, hay que volver a hacer esto con el cable.'
        Paso 'Listo! Conectado sin cable' 100
    } else {
        Log '   No se pudo conectar. Revisá que la PC y el celular estén en el mismo WiFi.'
        Paso 'No se pudo conectar sin cable' 100
    }
}

# ---------- Informe del celular ----------
$tInforme = {
    Log ''
    Paso 'Armando el informe del celular' 20
    $r = Script @'
echo "MARCA=$(getprop ro.product.manufacturer)"
echo "MODELO=$(getprop ro.product.model)"
echo "ANDROID=$(getprop ro.build.version.release)"
echo "PARCHE=$(getprop ro.build.version.security_patch)"
echo "CPU=$(getprop ro.soc.model)"
echo "HW=$(getprop ro.board.platform)"
echo "MEMT=$(grep MemTotal /proc/meminfo | tr -s ' ' | cut -d' ' -f2)"
echo "MEML=$(grep MemAvailable /proc/meminfo | tr -s ' ' | cut -d' ' -f2)"
echo "DISCO=$(df -k /data | tail -1 | tr -s ' ' | cut -d' ' -f2-4)"
echo "PANT=$(wm size | tail -1 | cut -d: -f2 | tr -d ' ')"
echo "BAT=$(dumpsys battery | grep level | head -1 | tr -d ' ' | cut -d: -f2)"
echo "BTEMP=$(dumpsys battery | grep temperature | head -1 | tr -d ' ' | cut -d: -f2)"
echo "BSALUD=$(dumpsys battery | grep -i health | head -1 | cut -d: -f2 | tr -d ' ')"
echo "BFULL=$(cat /sys/class/power_supply/battery/charge_full 2>/dev/null)"
echo "BDIS=$(cat /sys/class/power_supply/battery/charge_full_design 2>/dev/null)"
echo "UP=$(cut -d. -f1 /proc/uptime)"
for p in $(pm list packages -3 | cut -d: -f2 | sort); do echo "APP|$p"; done
'@
    $Sync.Progreso = 70
    $d = @{}
    $apps = New-Object System.Collections.ArrayList
    foreach ($l in $r) {
        if ($l -match '^APP\|([\w\.]+)$') { [void]$apps.Add((Nombre-Lindo $matches[1])); continue }
        if ($l -match '^(\w+)=(.*)$') { $d[$matches[1]] = $matches[2].Trim() }
    }
    function Html-Seguro([string]$t) { return [System.Net.WebUtility]::HtmlEncode($t) }
    $filas = New-Object System.Collections.ArrayList
    function Fila($k, $v) { if ($v) { [void]$filas.Add('<tr><td>' + (Html-Seguro $k) + '</td><td>' + (Html-Seguro ([string]$v)) + '</td></tr>') } }
    $marca = [string]$d['MARCA']
    if ($marca) { $marca = $marca.Substring(0, 1).ToUpper() + $marca.Substring(1) }
    Fila 'Marca' $marca
    Fila 'Modelo' $d['MODELO']
    Fila 'Android' $d['ANDROID']
    Fila 'Última actualización de seguridad' $d['PARCHE']
    $cpu = $d['CPU']; if (-not $cpu) { $cpu = $d['HW'] }
    Fila 'Procesador' $cpu
    if ($d['MEMT'] -match '^\d+$') {
        $tot = [Math]::Ceiling([double]$d['MEMT'] / 1MB)
        $lib = ''
        if ($d['MEML'] -match '^\d+$') { $lib = '  (libre ahora: ' + (Tamano ([double]$d['MEML'] * 1KB)) + ')' }
        Fila 'Memoria RAM' ([string]$tot + ' GB' + $lib)
    }
    $p = ([string]$d['DISCO']).Split(' ')
    if ($p.Count -ge 3 -and $p[0] -match '^\d+$') {
        Fila 'Almacenamiento' ((Tamano ([double]$p[0] * 1KB)) + ' en total, ' + (Tamano ([double]$p[1] * 1KB)) + ' usados, ' + (Tamano ([double]$p[2] * 1KB)) + ' libres')
    }
    Fila 'Pantalla' ($d['PANT'] -replace 'x', ' x ')
    $bat = ''
    if ($d['BAT']) { $bat = $d['BAT'] + '% de carga' }
    if ($d['BTEMP'] -match '^\d+$') { $bat += ', ' + [int]([int]$d['BTEMP'] / 10) + '°C' }
    Fila 'Batería' $bat
    $salud = @{ '1' = 'No se sabe'; '2' = 'Buena'; '3' = 'Muy caliente'; '4' = 'Gastada'; '5' = 'Problema de voltaje'; '6' = 'Falla'; '7' = 'Muy fría' }
    if ($salud.ContainsKey([string]$d['BSALUD'])) { Fila 'Estado de la batería' $salud[[string]$d['BSALUD']] }
    if ($d['BFULL'] -match '^\d+$' -and $d['BDIS'] -match '^\d+$' -and [double]$d['BDIS'] -gt 0) {
        Fila 'Capacidad de la batería' ([string][Math]::Min(100, [Math]::Round(100 * [double]$d['BFULL'] / [double]$d['BDIS'])) + '% de cuando era nueva')
    }
    if ($d['UP'] -match '^\d+$') {
        $ts = [TimeSpan]::FromSeconds([double]$d['UP'])
        Fila 'Prendido sin reiniciar' ([string][int][Math]::Floor($ts.TotalDays) + ' días y ' + $ts.Hours + ' horas')
    }
    Fila 'Apps instaladas por vos' $apps.Count

    $fecha = Get-Date -Format 'dd/MM/yyyy HH:mm'
    $listaApps = ($apps | Sort-Object | ForEach-Object { '<span>' + (Html-Seguro $_) + '</span>' }) -join ''
    $html = @"
<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><title>Informe del celular</title>
<style>
body{background:#0f1117;color:#f2f3f7;font-family:'Segoe UI',sans-serif;max-width:820px;margin:40px auto;padding:0 20px}
h1{margin:0 0 4px;font-size:28px}.sub{color:#a7aebd;margin-bottom:28px}
.card{background:#191d26;border-radius:14px;padding:22px 26px;margin-bottom:20px}
h2{font-size:17px;color:#b9a8ff;margin:0 0 14px}
table{width:100%;border-collapse:collapse}td{padding:9px 0;border-bottom:1px solid #2c3242;vertical-align:top}
td:first-child{color:#a7aebd;width:42%}tr:last-child td{border-bottom:none}
.apps{display:flex;flex-wrap:wrap;gap:8px}.apps span{background:#222733;border-radius:8px;padding:5px 11px;font-size:14px}
@media print{body{background:#fff;color:#000}.card{background:#f3f3f6}td:first-child,.sub{color:#555}h2{color:#5a3fd6}.apps span{background:#e6e6ee}}
</style></head><body>
<h1>Informe del celular</h1><div class="sub">$(Html-Seguro ($marca + ' ' + $d['MODELO'])) &middot; hecho el $fecha</div>
<div class="card"><h2>Datos principales</h2><table>$($filas -join '')</table></div>
<div class="card"><h2>Apps instaladas por vos ($($apps.Count))</h2><div class="apps">$listaApps</div></div>
</body></html>
"@
    try { $null = New-Item -ItemType Directory -Path $Arg -Force -ErrorAction Stop }
    catch { Log ('No se pudo crear la carpeta: ' + $Arg); $Sync.Paso = 'No se pudo crear la carpeta'; return }
    $nom = ('Informe ' + $d['MODELO'] + ' ' + (Get-Date -Format 'yyyy-MM-dd HH.mm') + '.html') -replace '[\\/:*?"<>|]', ''
    $archivo = [System.IO.Path]::Combine($Arg, $nom)
    [System.IO.File]::WriteAllText($archivo, $html, (New-Object System.Text.UTF8Encoding($true)))
    Log ('   Guardado en: ' + $archivo)
    Log '   Se abre en el navegador. Para guardarlo como PDF: Ctrl + P y elegí "Guardar como PDF".'
    Paso 'Listo! Informe guardado en la PC' 100
    Start-Process $archivo
}

# ---------- Memoria extra (parte del almacenamiento usada como memoria) ----------
$tMemExtra = {
    Log ''
    Paso 'Revisando la memoria extra' 30
    $r = Script @'
cat /proc/swaps 2>/dev/null | tail -n +2 | tr -s ' \t' ' ' | sed 's/^/SWAP|/'
grep -E 'MemTotal|SwapTotal' /proc/meminfo | tr -s ' ' | sed 's/^/MEM|/'
'@
    [double]$extra = 0; [double]$comp = 0; [double]$swapTot = 0; [double]$ram = 0; $leyo = $false
    foreach ($l in $r) {
        if ($l -match '^SWAP\|(\S+) (\S+) (\d+)') {
            $leyo = $true
            if ($matches[1] -match 'zram') { $comp += [double]$matches[3] * 1KB } else { $extra += [double]$matches[3] * 1KB }
        }
        elseif ($l -match '^MEM\|MemTotal: (\d+)') { $ram = [double]$matches[1] * 1KB }
        elseif ($l -match '^MEM\|SwapTotal: (\d+)') { $swapTot = [double]$matches[1] * 1KB }
    }
    if ($ram -gt 0) { Log ('   Memoria real del celular: ' + [Math]::Ceiling($ram / 1GB) + ' GB') }
    if ($leyo) {
        if ($comp -gt 0) { Log ('   Memoria comprimida: ' + (Tamano $comp) + '  (es normal y rápida, conviene dejarla)') }
        if ($extra -gt 0) { Log ('   Memoria extra sacada del almacenamiento: ' + (Tamano $extra) + '  (esta es la lenta)') }
        else { Log '   No usa almacenamiento como memoria extra. ¡Está bien así!' }
    } elseif ($swapTot -gt 0) {
        Log ('   Memoria extra total: ' + (Tamano $swapTot) + ' (tu celular no deja ver de dónde sale)')
        $extra = -1
    }
    $Sync.Datos = @{ Extra = $extra }
    Paso 'Listo! Mirá el resultado en el detalle de abajo' 100
}

# ---------- Modo rendimiento por juego (lo guarda el celular, anda sin la PC) ----------
$tBuscarJuegos = {
    Log ''
    Paso 'Buscando tus juegos' 1
    $sdk = 0
    [void][int]::TryParse(((Ejecutar 'shell getprop ro.build.version.sdk') -join '').Trim(), [ref]$sdk)
    if ($sdk -lt 31) { $Sync.Datos = @{ Viejo = $true }; Paso 'Tu celular no tiene modos por juego (hace falta Android 12 o más nuevo)' 100; return }
    $r = Script -Desde 1 -Hasta 99 @'
lista=$(pm list packages -3 | cut -d: -f2 | sort)
echo "TOTAL=$(echo "$lista" | grep -c .)"
for p in $lista; do
  s=$(cmd game list-modes "$p" 2>&1 | tr '\n' ' ')
  echo "JUEGO|$p|$s"
done
'@
    $res = New-Object System.Collections.ArrayList
    $sinLista = $false
    foreach ($l in $r) {
        if ($l -notmatch '^JUEGO\|([\w\.]+)\|(.*)$') { continue }
        $p = $matches[1]; $s = $matches[2]
        if ($s -match '(?i)unknown command|unknown option') { $sinLista = $true; break }
        if ($s -match '(?i)not a game|not found|exception|error|invalid') { continue }
        $modo = 'standard'
        if ($s -match '(?i)current[^:]*:\s*(\w+)') { $modo = $matches[1].ToLower() }
        [void]$res.Add(@{ P = $p; Modo = $modo })
    }
    if ($sinLista) { $Sync.Datos = @{ Viejo = $true }; Paso 'Tu celular no deja ver los modos de juego' 100; return }
    $Sync.Datos = $res
    Paso ('Listo! Se encontraron ' + $res.Count + ' juegos') 100
}

$tModoJuego = {
    Log ''
    $modo = $Arg.Modo
    if ($modo -eq 'performance') { Paso 'Poniendo los juegos marcados en modo rendimiento' 1 } else { Paso 'Volviendo los juegos marcados a modo normal' 1 }
    $i = 0
    foreach ($a in $Arg.Apps) {
        $r = (Ejecutar ('shell cmd game mode ' + $modo + ' ' + $a.P)) -join ' '
        if ($r -match '(?i)error|exception|not|invalid|unknown') { Log ('   No se pudo cambiar: ' + $a.N) }
        elseif ($modo -eq 'performance') { Log ('   Modo rendimiento: ' + $a.N) } else { Log ('   Modo normal: ' + $a.N) }
        $i++
        $Sync.Progreso = 100 * $i / $Arg.Apps.Count
    }
    Log '   El celular lo recuerda: se aplica solo cada vez que abrís ese juego, aunque no esté conectado a la PC.'
    Paso 'Listo! Modos de juego cambiados' 100
}

# ---------- Apps que despiertan el celular ----------
$tBuscarWake = {
    Log ''
    Paso 'Revisando qué apps despiertan el celular' 1
    $r = Script -Desde 1 -Hasta 99 @'
lista=$(pm list packages -3 | cut -d: -f2 | sort)
echo "TOTAL=$(echo "$lista" | grep -c .)"
for p in $lista; do
  s=$(cmd appops get "$p" WAKE_LOCK 2>/dev/null | head -1)
  echo "W|$p|$s"
done
'@
    $res = New-Object System.Collections.ArrayList
    foreach ($l in $r) {
        if ($l -notmatch '^W\|([\w\.]+)\|(.*)$') { continue }
        $p = $matches[1]; $s = $matches[2]
        $seg = -1
        if ($s -match 'time=\+((?:\d+d)?(?:\d+h)?(?:\d+m)?(?:\d+s)?)') {
            $t = $matches[1]; $seg = 0
            if ($t -match '(\d+)d') { $seg += [int]$matches[1] * 86400 }
            if ($t -match '(\d+)h') { $seg += [int]$matches[1] * 3600 }
            if ($t -match '(\d+)m(?!s)') { $seg += [int]$matches[1] * 60 }
            if ($t -match '(\d+)s') { $seg += [int]$matches[1] }
        }
        [void]$res.Add(@{ P = $p; B = ($s -match 'ignore'); Seg = $seg })
    }
    $orden = @($res | Sort-Object @{ Expression = { if ($_.Seg -lt 0) { [int]::MaxValue } else { $_.Seg } } })
    $Sync.Datos = $orden
    Paso ('Listo! Se revisaron ' + $orden.Count + ' apps') 100
}

$tWake = {
    Log ''
    $modo = $Arg.Modo
    if ($modo -eq 'ignore') { Paso 'Bloqueando que esas apps despierten el celular' 1 } else { Paso 'Permitiendo que esas apps despierten el celular' 1 }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('f=/data/local/tmp/opt_wake.txt; touch $f')
    [void]$sb.AppendLine('echo "TOTAL=' + $Arg.Apps.Count + '"')
    foreach ($a in $Arg.Apps) {
        $p = $a.P
        if ($p -notmatch '^[\w\.]+$') { continue }
        [void]$sb.AppendLine('if ! grep -q "^' + $p + '|" $f; then s=$(cmd appops get ' + $p + ' WAKE_LOCK 2>/dev/null); case "$s" in *ignore*) m=ignore;; *) m=allow;; esac; echo "' + $p + '|$m" >> $f; fi')
        [void]$sb.AppendLine('cmd appops set ' + $p + ' WAKE_LOCK ' + $modo + ' >/dev/null 2>&1')
        [void]$sb.AppendLine('echo "OK|' + $p + '"')
    }
    $r = Script $sb.ToString() -Desde 1 -Hasta 99
    $nombres = @{}
    foreach ($a in $Arg.Apps) { $nombres[$a.P] = $a.N }
    foreach ($l in $r) {
        if ($l -match '^OK\|(.+)$') {
            if ($modo -eq 'ignore') { Log ('   Bloqueada: ' + $nombres[$matches[1]]) } else { Log ('   Permitida: ' + $nombres[$matches[1]]) }
        }
    }
    Paso 'Listo! Cambios hechos' 100
}

# ---------- No molestar ----------
$tSilencio = {
    Log ''
    if ($Arg -eq 'on') {
        Paso 'Activando "No molestar"' 50
        $r = (Ejecutar 'shell cmd notification set_dnd priority') -join ' '
    } else {
        Paso 'Desactivando "No molestar"' 50
        $r = (Ejecutar 'shell cmd notification set_dnd off') -join ' '
    }
    if ($r -match '(?i)unknown|error|exception') { Log '   Tu celular no deja cambiar esto desde la PC.'; Paso 'No se pudo cambiar "No molestar"' 100; return }
    if ($Arg -eq 'on') {
        Log '   El celular no suena ni vibra. Las alarmas y tus contactos favoritos sí pueden sonar.'
        Paso 'Listo! "No molestar" activado' 100
    } else { Paso 'Listo! "No molestar" desactivado' 100 }
}

# ---------- Escribir en el celular ----------
$tTexto = {
    Log ''
    Paso 'Escribiendo en el celular' 1
    $orig = [string]$Arg.Texto
    $t = (SinTildes $orig) -replace "`r?`n", ' '
    $t = $t -replace '[^\x20-\x7E]', ''
    if ($t -ne ($orig -replace "`r?`n", ' ')) { Log '   Ojo: las tildes, la ñ y los emojis se mandan sin acento o se saltean (Android no deja escribirlos desde la PC).' }
    if (-not $t.Trim()) { Paso 'No había nada para escribir' 100; return }
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $t.Length; $i += 60) {
        $parte = $t.Substring($i, [Math]::Min(60, $t.Length - $i))
        $parte = ($parte -replace "'", "'\''") -replace ' ', '%s'
        [void]$sb.AppendLine("input text '" + $parte + "'")
    }
    if ($Arg.Enter) { [void]$sb.AppendLine('input keyevent 66') }
    $null = Script $sb.ToString()
    Paso 'Listo! Texto escrito en el celular' 100
}

$tLink = {
    Log ''
    Paso 'Abriendo el link en el celular' 50
    $u = ([string]$Arg).Trim()
    if ($u -notmatch '^(?i)https?://') { $u = 'https://' + $u }
    $null = Script ("am start -a android.intent.action.VIEW -d '" + ($u -replace "'", "'\''") + "' >/dev/null 2>&1")
    Log ('   ' + $u)
    Paso 'Listo! Link abierto en el celular' 100
}

# ---------- Notificaciones (se revisa sola cada pocos segundos) ----------
$tNotif = {
    $r = Script @'
dumpsys notification --noredact | grep -E 'NotificationRecord\(|android\.title=|android\.text=|android\.bigText='
'@
    $res = New-Object System.Collections.ArrayList
    $act = $null
    foreach ($l in $r) {
        if ($l -match 'NotificationRecord\(.*pkg=(\S+)') {
            if ($act) { [void]$res.Add($act) }
            $act = @{ Pkg = $matches[1]; Titulo = ''; Texto = '' }
            continue
        }
        if (-not $act) { continue }
        if ($l -match 'android\.title=\w+ \((.*)\)\s*$') { if (-not $act.Titulo) { $act.Titulo = $matches[1] } }
        elseif ($l -match 'android\.(?:bigText|text)=\w+ \((.*)\)\s*$') { if (-not $act.Texto -or $l -match 'bigText') { $act.Texto = $matches[1] } }
    }
    if ($act) { [void]$res.Add($act) }
    $Sync.Notifs = $res
}

# ---------- Administrador de tareas: qué está usando memoria ----------
$tProcesos = {
    Log ''
    Paso 'Viendo qué está usando la memoria' 20
    $r = Script @'
d=$(dumpsys meminfo)
s=$(echo "$d" | sed -n '/Total PSS by process/,/Total PSS by OOM/p' | grep 'K: ')
[ -z "$s" ] && s=$(echo "$d" | sed -n '/Total RSS by process/,/Total RSS by OOM/p' | grep 'K: ')
echo "$s" | sed 's/^/P|/'
echo "$d" | grep -E '^ *(Total RAM|Free RAM|Used RAM):' | sed 's/^ */R|/'
for p in $(pm list packages -3 | cut -d: -f2); do echo "U|$p"; done
'@
    $Sync.Progreso = 70
    $usuario = @{}
    foreach ($l in $r) { if ($l -match '^U\|([\w\.]+)$') { $usuario[$matches[1]] = 1 } }
    $porApp = @{}
    $total = 0.0; $libre = 0.0; $usada = 0.0
    foreach ($l in $r) {
        if ($l -match '^P\|\s*([\d,\.]+)K:\s+(\S+)') {
            $kb = [double]($matches[1] -replace '[,\.]', '')
            $pk = $matches[2].Split(':')[0]
            if ($porApp.ContainsKey($pk)) { $porApp[$pk] += $kb } else { $porApp[$pk] = $kb }
        }
        elseif ($l -match '^R\|Total RAM:\s*([\d,\.]+)K') { $total = [double]($matches[1] -replace '[,\.]', '') * 1KB }
        elseif ($l -match '^R\|Free RAM:\s*([\d,\.]+)K') { $libre = [double]($matches[1] -replace '[,\.]', '') * 1KB }
        elseif ($l -match '^R\|Used RAM:\s*([\d,\.]+)K') { $usada = [double]($matches[1] -replace '[,\.]', '') * 1KB }
    }
    # Apps de Google que se pueden cerrar sin problema
    $cerrables = 'com.android.chrome|com.google.android.youtube|com.google.android.apps.photos|com.google.android.gm|com.google.android.apps.maps|com.google.android.apps.youtube.music|com.android.vending|com.google.android.googlequicksearchbox|com.google.android.apps.docs|com.google.android.calendar|com.google.android.keep'
    $res = New-Object System.Collections.ArrayList
    foreach ($k in $porApp.Keys) {
        $esApp = $usuario.ContainsKey($k) -or ($k -match ('^(' + $cerrables.Replace('.', '\.') + ')$'))
        if ($k -match 'launcher|inputmethod|keyboard|swiftkey') { $esApp = $false }
        [void]$res.Add(@{ P = $k; B = $porApp[$k] * 1KB; App = $esApp })
    }
    $orden = @($res | Sort-Object @{ Expression = { $_.B }; Descending = $true })
    $Sync.Datos = @{ Lista = $orden; Total = $total; Libre = $libre; Usada = $usada }
    if ($total -gt 0) { Log ('   Memoria: ' + (Tamano $usada) + ' en uso de ' + (Tamano $total)) }
    Log '   Lo de "Sistema" es Android funcionando: no se puede (ni conviene) cerrar.'
    Paso 'Listo! Mirá la lista' 100
}

$tCerrarSel = {
    Log ''
    $antes = Estado -SinLog
    Paso 'Cerrando las apps marcadas' 1
    $i = 0
    foreach ($a in $Arg) {
        $null = Ejecutar ('shell am force-stop ' + $a.P)
        Log ('   Cerrada: ' + $a.N)
        $i++
        $Sync.Progreso = 90 * $i / $Arg.Count
    }
    Start-Sleep -Seconds 2
    $despues = Estado -SinLog
    if ([string]$antes.MEM -match '^\d+$' -and [string]$despues.MEM -match '^\d+$') {
        $ganado = ([double]$despues.MEM - [double]$antes.MEM) * 1MB
        if ($ganado -gt 0) { Log ('   Se liberaron ' + (Tamano $ganado) + ' de memoria.') }
    }
    Log '   Si vuelven a abrirse solas, es porque el celular las necesita (ej. para avisos).'
    $Sync.Datos = @{ Tipo = 'Cerrar apps'; Antes = $antes; Despues = $despues }
    Paso 'Listo! Apps cerradas' 100
}

# ---------- Temporales por app ----------
$tBuscarCache = {
    Log ''
    Paso 'Viendo cuántos temporales juntó cada app' 20
    $r = Script @'
echo "SDK=$(getprop ro.build.version.sdk)"
dumpsys diskstats | grep -E '^(Package Names|Cache Sizes):'
'@
    $nombres = @(); $tam = @(); $sdk = 0
    foreach ($l in $r) {
        if ($l -match '^SDK=(\d+)') { $sdk = [int]$matches[1] }
        elseif ($l -match '^Package Names:') { $nombres = @([regex]::Matches($l, '"([^"]+)"') | ForEach-Object { $_.Groups[1].Value }) }
        elseif ($l -match '^Cache Sizes:\s*\[(.*)\]') { $tam = $matches[1].Split(',') }
    }
    $res = New-Object System.Collections.ArrayList
    for ($i = 0; $i -lt $nombres.Count -and $i -lt $tam.Count; $i++) {
        [double]$b = 0
        [void][double]::TryParse($tam[$i].Trim(), [ref]$b)
        if ($b -ge 1MB) { [void]$res.Add(@{ P = $nombres[$i]; B = $b }) }
    }
    $orden = @($res | Sort-Object @{ Expression = { $_.B }; Descending = $true })
    $Sync.Datos = @{ Lista = $orden; Sdk = $sdk }
    Paso ('Listo! ' + $orden.Count + ' apps tienen temporales') 100
}

$tLimpiarCache = {
    Log ''
    $sdk = 0
    [void][int]::TryParse(((Ejecutar 'shell getprop ro.build.version.sdk') -join '').Trim(), [ref]$sdk)
    # Solo desde Android 14 se pueden borrar los temporales de UNA app sin tocar sus datos
    if ($sdk -lt 34) {
        Log '   Tu celular no deja limpiar app por app (hace falta Android 14). Usá "Limpiar todas las apps".'
        Paso 'Tu celular no permite limpiar app por app' 100
        return
    }
    $antes = Estado -SinLog
    Paso 'Limpiando los temporales de las apps marcadas' 1
    $i = 0
    foreach ($a in $Arg) {
        if ($a.P -notmatch '^[\w\.]+$') { continue }
        $r = (Ejecutar ('shell pm clear --cache-only ' + $a.P)) -join ' '
        if ($r -match 'Success') { Log ('   Limpia: ' + $a.N) } else { Log ('   No se pudo limpiar: ' + $a.N) }
        $i++
        $Sync.Progreso = 95 * $i / $Arg.Count
    }
    $despues = Estado -SinLog
    Log '   Solo se borraron archivos temporales: tus sesiones, chats y fotos siguen igual.'
    $Sync.Datos = @{ Tipo = 'Limpiar temporales de apps'; Antes = $antes; Despues = $despues }
    Paso 'Listo! Temporales borrados' 100
}

# ---------- Actualizaciones ----------
$tBuscarAct = {
    Log ''
    Paso 'Revisando cuándo se actualizó cada app' 1
    $r = Script -Desde 1 -Hasta 95 @'
echo "PARCHE=$(getprop ro.build.version.security_patch)"
lista=$(pm list packages -3 | cut -d: -f2 | sort)
echo "TOTAL=$(echo "$lista" | grep -c .)"
for p in $lista; do
  echo "A|$p|$(dumpsys package "$p" | grep -m1 lastUpdateTime | cut -d= -f2)"
done
'@
    $res = New-Object System.Collections.ArrayList
    $parche = ''
    foreach ($l in $r) {
        if ($l -match '^PARCHE=(.*)$') { $parche = $matches[1].Trim(); continue }
        if ($l -match '^A\|([\w\.]+)\|(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})') {
            $f = [DateTime]::MinValue
            if ([DateTime]::TryParseExact($matches[2], 'yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$f)) {
                [void]$res.Add(@{ P = $matches[1]; D = [int][Math]::Floor(([DateTime]::Now - $f).TotalDays) })
            }
        }
    }
    if ($parche -match '^\d{4}-\d{2}-\d{2}$') {
        $dp = [int][Math]::Floor(([DateTime]::Now - [DateTime]::ParseExact($parche, 'yyyy-MM-dd', $null)).TotalDays)
        Log ('   Última actualización de seguridad de Android: ' + $parche + ' (hace ' + $dp + ' días)')
        if ($dp -gt 180) { Log '   Es vieja: fijate en Ajustes > Sistema > Actualizaciones si hay una nueva.' }
    }
    $orden = @($res | Sort-Object @{ Expression = { $_.D }; Descending = $true })
    $Sync.Datos = $orden
    Paso ('Listo! Se revisaron ' + $orden.Count + ' apps') 100
}

$tAbrirPlay = {
    Log ''
    Paso 'Abriendo Play Store en el celular' 50
    if ($Arg) {
        $null = Ejecutar ("shell am start -a android.intent.action.VIEW -d 'market://details?id=" + $Arg + "'")
        Log '   Si aparece el botón "Actualizar", tocalo.'
    } else {
        $null = Ejecutar 'shell monkey -p com.android.vending -c android.intent.category.LAUNCHER 1'
        Log '   En el celular: tocá tu foto (arriba a la derecha) > "Administrar apps y dispositivo" > "Actualizar todo".'
    }
    Paso 'Listo! Play Store abierto en el celular' 100
}

# ---------- Recordatorio (queda como alarma en el celular, anda sin la PC) ----------
$tRecordatorio = {
    Log ''
    Paso 'Creando el recordatorio en el celular' 50
    $txt = ([string]$Arg.Texto).Trim()
    if (-not $txt) { $txt = 'Recordatorio' }
    $txt = ($txt -replace "`r?`n", ' ') -replace "'", "'\''"
    $r = Script ("am start -a android.intent.action.SET_ALARM --ei android.intent.extra.alarm.HOUR " + [int]$Arg.H + " --ei android.intent.extra.alarm.MINUTES " + [int]$Arg.M + " --es android.intent.extra.alarm.MESSAGE '" + $txt + "' --ez android.intent.extra.alarm.SKIP_UI true 2>&1")
    if (($r -join ' ') -match '(?i)error|exception|unable') {
        Log '   Tu app de reloj no dejó crear el recordatorio.'
        Paso 'No se pudo crear el recordatorio' 100
        return
    }
    Log ('   Va a sonar a las ' + ('{0:00}:{1:00}' -f [int]$Arg.H, [int]$Arg.M) + ' con el mensaje: ' + $Arg.Texto)
    Log '   Queda guardado como alarma en el celular: suena aunque lo desconectes de la PC.'
    Paso 'Listo! Recordatorio creado' 100
}

$tVerAlarmas = { Log ''; Paso 'Abriendo las alarmas en el celular' 50; $null = Ejecutar 'shell am start -a android.intent.action.SHOW_ALARMS'; Paso 'Listo! Alarmas abiertas en el celular' 100 }

# ---------- Modo concentración ----------
$tBuscarConc = {
    Log ''
    Paso 'Buscando tus apps' 30
    $r = Script @'
pm list packages -3 | cut -d: -f2
pm list packages com.google.android.youtube | cut -d: -f2
'@
    $res = New-Object System.Collections.ArrayList
    $vistos = @{}
    foreach ($l in $r) { $p = $l.Trim(); if ($p -match '^[\w\.]+$' -and -not $vistos.ContainsKey($p)) { $vistos[$p] = 1; [void]$res.Add($p) } }
    $Sync.Datos = $res
    Paso 'Listo! Elegí qué bloquear' 100
}

# $Arg = @{ Apps = lista; Minutos = 0 (sin fin) o cantidad }
$tConcentrar = {
    Log ''
    Paso 'Empezando el modo concentración' 10
    $seg = [int]$Arg.Minutos * 60
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('f=/data/local/tmp/opt_concentracion.txt')
    [void]$sb.AppendLine('w=/data/local/tmp/opt_fin_conc.sh')
    [void]$sb.AppendLine('pkill -f opt_fin_conc >/dev/null 2>&1')
    if ($seg -gt 0) { [void]$sb.AppendLine('fin=$(( $(date +%s) + ' + $seg + ' ))') } else { [void]$sb.AppendLine('fin=0') }
    [void]$sb.AppendLine('echo "FIN=$fin" > $f')
    foreach ($a in $Arg.Apps) {
        if ($a.P -notmatch '^[\w\.]+$') { continue }
        [void]$sb.AppendLine('echo "APP=' + $a.P + '" >> $f')
        [void]$sb.AppendLine('am force-stop ' + $a.P)
        [void]$sb.AppendLine('r=$(pm suspend --user 0 ' + $a.P + ' 2>&1); case "$r" in *true*) echo "OK|' + $a.P + '";; *) echo "NO|' + $a.P + '";; esac')
    }
    [void]$sb.AppendLine('cmd notification set_dnd priority >/dev/null 2>&1')
    if ($seg -gt 0) {
        # El celular se encarga solo de terminarla, aunque lo desconectes de la PC
        [void]$sb.AppendLine("cat > `$w <<'FINCONC'")
        [void]$sb.AppendLine('f=/data/local/tmp/opt_concentracion.txt')
        [void]$sb.AppendLine('sleep ' + $seg)
        [void]$sb.AppendLine('if [ -f $f ] && grep -q "^FIN=' + '$1' + '$" $f; then')
        [void]$sb.AppendLine('  for p in $(grep "^APP=" $f | cut -d= -f2); do pm unsuspend --user 0 $p >/dev/null 2>&1; done')
        [void]$sb.AppendLine('  cmd notification set_dnd off >/dev/null 2>&1')
        [void]$sb.AppendLine("  cmd notification post -t Optimizador opt 'Termino el modo concentracion' >/dev/null 2>&1")
        [void]$sb.AppendLine('  rm -f $f')
        [void]$sb.AppendLine('fi')
        [void]$sb.AppendLine('FINCONC')
        [void]$sb.AppendLine('if command -v setsid >/dev/null 2>&1; then setsid sh $w $fin >/dev/null 2>&1 < /dev/null & else nohup sh $w $fin >/dev/null 2>&1 < /dev/null & fi')
    }
    $r = Script $sb.ToString()
    $ok = 0
    $nombres = @{}
    foreach ($a in $Arg.Apps) { $nombres[$a.P] = $a.N }
    foreach ($l in $r) {
        if ($l -match '^OK\|(.+)$') { $ok++; Log ('   Bloqueada: ' + $nombres[$matches[1]]) }
        elseif ($l -match '^NO\|(.+)$') { Log ('   No se pudo bloquear: ' + $nombres[$matches[1]]) }
    }
    Log '   "No molestar" activado. Si tocás una app bloqueada, el celular te avisa que está en pausa.'
    if ($seg -gt 0) { Log ('   Termina sola en ' + $Arg.Minutos + ' minutos, aunque desconectes el celular.') }
    else { Log '   Dura hasta que toques "Terminar ahora".' }
    $Sync.Conc = @{ Ok = ($ok -gt 0) }
    Paso ('Listo! Concentración activada: ' + $ok + ' apps bloqueadas') 100
}

$tTerminarConc = {
    Log ''
    Paso 'Terminando el modo concentración' 30
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('f=/data/local/tmp/opt_concentracion.txt')
    [void]$sb.AppendLine('pkill -f opt_fin_conc >/dev/null 2>&1')
    [void]$sb.AppendLine('if [ -f $f ]; then for p in $(grep "^APP=" $f | cut -d= -f2); do pm unsuspend --user 0 $p >/dev/null 2>&1; done; fi')
    foreach ($a in @($Arg)) { if ($a -and $a.P -match '^[\w\.]+$') { [void]$sb.AppendLine('pm unsuspend --user 0 ' + $a.P + ' >/dev/null 2>&1') } }
    [void]$sb.AppendLine('cmd notification set_dnd off >/dev/null 2>&1')
    [void]$sb.AppendLine('rm -f $f /data/local/tmp/opt_fin_conc.sh')
    $null = Script $sb.ToString()
    Log '   Las apps volvieron a funcionar y "No molestar" se apagó.'
    Paso 'Listo! Terminó el modo concentración' 100
}

# ---------- DNS (cambia cómo el celular encuentra las páginas) ----------
# $Arg = '' (automático) o el nombre del servidor
$tDns = {
    Log ''
    $h = ([string]$Arg).Trim().ToLower()
    if ($h -and $h -notmatch '^[a-z0-9][a-z0-9\.\-]+$') { Paso 'Ese nombre de DNS no es válido' 100; return }
    Paso 'Cambiando el DNS del celular' 40
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('g=/data/local/tmp/opt_dns.txt')
    [void]$sb.AppendLine('if [ ! -f $g ]; then echo "mode=$(settings get global private_dns_mode)" > $g; echo "spec=$(settings get global private_dns_specifier)" >> $g; fi')
    if ($h) {
        [void]$sb.AppendLine('settings put global private_dns_specifier ' + $h)
        [void]$sb.AppendLine('settings put global private_dns_mode hostname')
    } else {
        [void]$sb.AppendLine('settings put global private_dns_mode opportunistic')
    }
    [void]$sb.AppendLine('echo "MODO=$(settings get global private_dns_mode)"')
    $r = Script $sb.ToString()
    if ($h) {
        Log ('   DNS en uso: ' + $h)
        Log '   Si alguna red WiFi (de bar, hotel, etc.) no te deja entrar, volvé a "Automático".'
    } else { Log '   DNS automático (el de tu WiFi o tu compañía).' }
    Paso 'Listo! DNS cambiado' 100
}

# ---------- Deshacer cambios uno por uno ----------
# $Arg = lista de claves: blur, noche, pantalla, busquedas, juego, anim, dns, dnd, fondo, pausa, wake, conc
$tDeshacer = {
    Log ''
    Paso 'Deshaciendo los cambios elegidos' 20
    $partes = @{
        blur      = @('settings put global disable_window_blurs 0', 'Desenfoque: vuelve a estar')
        noche     = @('cmd uimode night no >/dev/null 2>&1', 'Modo oscuro: apagado')
        pantalla  = @('if [ -f $f ] && grep -q "^peak=" $f; then r system peak_refresh_rate "$(v peak)"; r system min_refresh_rate "$(v min)"; r secure refresh_rate_mode "$(v mode)"; else settings delete system min_refresh_rate >/dev/null 2>&1; fi', 'Pantalla: frecuencia normal')
        busquedas = @('x=$(v wifi); { [ -z "$x" ] || [ "$x" = "null" ]; } && x=1; settings put global wifi_scan_always_enabled $x; y=$(v ble); { [ -z "$y" ] || [ "$y" = "null" ]; } && y=1; settings put global ble_scan_always_enabled $y', 'Búsquedas de fondo: como antes')
        juego     = @('cmd power set-fixed-performance-mode-enabled false >/dev/null 2>&1; rm -f /data/local/tmp/opt_juego.txt', 'Modo juego: apagado')
        anim      = @('for k in window_animation_scale transition_animation_scale animator_duration_scale; do settings put global $k 1; done', 'Animaciones: normales')
        dns       = @('d=/data/local/tmp/opt_dns.txt; if [ -f $d ]; then r global private_dns_mode "$(grep "^mode=" $d | cut -d= -f2)"; r global private_dns_specifier "$(grep "^spec=" $d | cut -d= -f2)"; rm -f $d; else settings put global private_dns_mode opportunistic; fi', 'DNS: automático')
        dnd       = @('cmd notification set_dnd off >/dev/null 2>&1', '"No molestar": apagado')
        fondo     = @('g=/data/local/tmp/opt_fondo.txt; if [ -f $g ]; then while IFS= read -r p; do [ -n "$p" ] && cmd appops set "$p" RUN_ANY_IN_BACKGROUND allow && am set-standby-bucket "$p" active >/dev/null 2>&1; done < $g; rm -f $g; fi', 'Apps en segundo plano: todas libres')
        pausa     = @('h=/data/local/tmp/opt_pausa.txt; if [ -f $h ]; then while IFS="|" read -r p m; do [ -n "$p" ] && cmd appops set --uid "$p" AUTO_REVOKE_PERMISSIONS_IF_UNUSED "$m" >/dev/null 2>&1; done < $h; rm -f $h; fi', 'Pausa de apps: como antes')
        wake      = @('w=/data/local/tmp/opt_wake.txt; if [ -f $w ]; then while IFS="|" read -r p m; do [ -n "$p" ] && cmd appops set "$p" WAKE_LOCK "$m" >/dev/null 2>&1; done < $w; rm -f $w; fi', 'Apps que despiertan el celular: como antes')
        tiempo    = @('g=/data/local/tmp/opt_tiempo.txt; if [ -f $g ]; then x=$(cat $g); [ -n "$x" ] && [ "$x" != "null" ] && settings put system screen_off_timeout $x; rm -f $g; fi', 'Tiempo de pantalla: como antes')
        oscurotodo = @('setprop debug.hwui.force_dark false', 'Modo oscuro forzado: apagado')
        conc      = @('c=/data/local/tmp/opt_concentracion.txt; pkill -f opt_fin_conc >/dev/null 2>&1; if [ -f $c ]; then for p in $(grep "^APP=" $c | cut -d= -f2); do pm unsuspend --user 0 $p >/dev/null 2>&1; done; rm -f $c; fi; cmd notification set_dnd off >/dev/null 2>&1', 'Concentración: terminada')
    }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('f=/data/local/tmp/opt_original.txt')
    [void]$sb.AppendLine('v() { [ -f $f ] && grep "^$1=" $f | cut -d= -f2; }')
    [void]$sb.AppendLine('r() { if [ -z "$3" ] || [ "$3" = "null" ]; then settings delete $1 $2 >/dev/null 2>&1; else settings put $1 $2 $3; fi; }')
    $hechos = @()
    foreach ($k in @($Arg)) {
        if ($partes.ContainsKey([string]$k)) { [void]$sb.AppendLine($partes[[string]$k][0]); $hechos += $partes[[string]$k][1] }
    }
    $null = Script $sb.ToString()
    foreach ($h in $hechos) { Log ('   ' + $h) }
    Paso 'Listo! Cambios deshechos' 100
}

# ---------- Apps de fábrica ----------
$tBuscarApps = {
    Log ''
    Paso 'Buscando apps de fábrica que se pueden apagar' 10
    $todas = @{}; $inst = @{}; $apag = @{}
    foreach ($x in (Ejecutar 'shell pm list packages -u')) { if ($x -match '^package:(.+)$') { $todas[$matches[1].Trim()] = 1 } }
    $Sync.Progreso = 40
    foreach ($x in (Ejecutar 'shell pm list packages')) { if ($x -match '^package:(.+)$') { $inst[$matches[1].Trim()] = 1 } }
    $Sync.Progreso = 70
    foreach ($x in (Ejecutar 'shell pm list packages -d')) { if ($x -match '^package:(.+)$') { $apag[$matches[1].Trim()] = 1 } }
    $res = New-Object System.Collections.ArrayList
    foreach ($a in $Arg) {
        $partes = $a.Split('|')
        $pk = $partes[0]
        if ($todas.ContainsKey($pk)) {
            $est = 'Activa'
            if ((-not $inst.ContainsKey($pk)) -or $apag.ContainsKey($pk)) { $est = 'Apagada' }
            [void]$res.Add(@{ P = $pk; N = $partes[1]; E = $est })
        }
    }
    $Sync.Datos = $res
    Paso ('Listo! Se encontraron ' + $res.Count + ' apps de fábrica') 100
}

$tApagarApps = {
    Log ''
    Paso 'Apagando apps de fábrica' 1
    $i = 0
    foreach ($a in $Arg) {
        $r = (Ejecutar ('shell pm disable-user --user 0 ' + $a.P)) -join ' '
        if ($r -match 'disabled') { Log ('   Apagada: ' + $a.N) }
        else {
            $r2 = (Ejecutar ('shell pm uninstall -k --user 0 ' + $a.P)) -join ' '
            if ($r2 -match 'Success') { Log ('   Apagada: ' + $a.N) } else { Log ('   No se pudo apagar: ' + $a.N) }
        }
        $i++
        $Sync.Progreso = 100 * $i / $Arg.Count
    }
    Paso 'Listo! Apps de fábrica apagadas' 100
}

$tActivarApps = {
    Log ''
    Paso 'Volviendo a activar apps' 1
    $i = 0
    foreach ($a in $Arg) {
        $null = Ejecutar ('shell cmd package install-existing ' + $a.P)
        $r = (Ejecutar ('shell pm enable --user 0 ' + $a.P)) -join ' '
        if ($r -match 'enabled') { Log ('   Activada: ' + $a.N) } else { Log ('   No se pudo activar: ' + $a.N) }
        $i++
        $Sync.Progreso = 100 * $i / $Arg.Count
    }
    Paso 'Listo! Apps activadas de nuevo' 100
}

# ==========================================================
#   Listas
# ==========================================================
$AppsFabrica = @(
    'com.facebook.system|Facebook (servicio de fábrica)'
    'com.facebook.appmanager|Facebook App Manager'
    'com.facebook.services|Facebook Services'
    'com.facebook.katana|Facebook (de fábrica)'
    'com.netflix.partner.activation|Netflix (activador de fábrica)'
    'com.netflix.mediaclient|Netflix (de fábrica)'
    'com.microsoft.skydrive|OneDrive'
    'com.microsoft.office.officehubrow|Microsoft Office'
    'com.microsoft.appmanager|Microsoft (enlace con Windows)'
    'com.linkedin.android|LinkedIn'
    'com.amazon.mShop.android.shopping|Amazon Shopping'
    'com.amazon.appmanager|Amazon App Manager'
    'com.booking|Booking'
    'com.spotify.music|Spotify (de fábrica)'
    'com.zhiliaoapp.musically|TikTok (de fábrica)'
    'com.google.android.apps.tachyon|Google Meet / Duo'
    'com.google.android.videos|Google TV / Play Películas'
    'com.google.android.apps.youtube.music|YouTube Music'
    'com.google.android.music|Play Música'
    'com.google.android.apps.magazines|Google Noticias'
    'com.google.android.apps.podcasts|Google Podcasts'
    'com.google.android.apps.books|Play Libros'
    'com.google.android.apps.subscriptions.red|Google One'
    'com.google.android.apps.fitness|Google Fit'
    'com.google.android.keep|Google Keep'
    'com.google.ar.lens|Google Lens'
    'com.samsung.android.bixby.agent|Bixby'
    'com.samsung.android.bixby.wakeup|Bixby (activación por voz)'
    'com.samsung.android.app.spage|Samsung Free / Bixby Home'
    'com.samsung.android.visionintelligence|Bixby Vision'
    'com.samsung.android.arzone|Samsung AR Zone'
    'com.samsung.android.aremoji|Samsung AR Emoji'
    'com.samsung.android.ardrawing|Samsung AR Doodle'
    'com.samsung.android.app.tips|Samsung Consejos'
    'com.samsung.android.kidsinstaller|Samsung Kids'
    'com.samsung.android.tvplus|Samsung TV Plus'
    'com.samsung.android.app.watchmanagerstub|Galaxy Wearable (acceso de fábrica)'
    'com.sec.android.app.sbrowser|Samsung Internet'
    'com.miui.msa.global|Publicidad de Xiaomi (MSA)'
    'com.miui.analytics|Estadísticas de Xiaomi'
    'com.xiaomi.glgm|Juegos de Xiaomi'
    'com.miui.videoplayer|Mi Video'
    'com.miui.player|Mi Música'
    'com.xiaomi.mipicks|GetApps (tienda de Xiaomi)'
    'com.mi.globalbrowser|Navegador de Xiaomi'
    'com.miui.yellowpage|Páginas Amarillas de Xiaomi'
    'com.motorola.help|Ayuda de Motorola'
    'com.motorola.genie|Ayuda del dispositivo (Motorola)'
    'com.motorola.motocare|Moto Care (soporte de Motorola)'
    'com.motorola.demo|Modo demostración de Motorola'
    'com.motorola.ccc.notification|Novedades de Motorola'
    'com.digitalproshare.filmapp|Film (app de fábrica)'
)

$Categorias = @(
    @{ Nombre = 'Fotos y videos de la cámara'; Carpeta = 'Camara'; Dirs = @('/sdcard/DCIM'); Marcada = $true }
    @{ Nombre = 'Capturas e imágenes'; Carpeta = 'Imagenes'; Dirs = @('/sdcard/Pictures'); Marcada = $true }
    @{ Nombre = 'WhatsApp (fotos, videos, audios, documentos)'; Carpeta = 'WhatsApp'; Dirs = @('/sdcard/Android/media/com.whatsapp/WhatsApp/Media', '/sdcard/WhatsApp/Media', '/sdcard/Android/media/com.whatsapp.w4b/WhatsApp Business/Media'); Marcada = $true }
    @{ Nombre = 'Videos'; Carpeta = 'Videos'; Dirs = @('/sdcard/Movies'); Marcada = $false }
    @{ Nombre = 'Descargas'; Carpeta = 'Descargas'; Dirs = @('/sdcard/Download'); Marcada = $false }
    @{ Nombre = 'Música'; Carpeta = 'Musica'; Dirs = @('/sdcard/Music'); Marcada = $false }
)

# ==========================================================
#   Colores y letras
# ==========================================================
function Color([string]$h) { return [System.Drawing.ColorTranslator]::FromHtml($h) }
$cFondo = Color '#071230'
$cLateral = Color '#050d26'
$cPanel = Color '#0e1f4d'
$cPanel2 = Color '#152a62'
$cHover = Color '#1c3678'
$cBorde = Color '#2b4790'
$cAcento = Color '#2f7bff'
$cAcentoHover = Color '#5a9bff'
$cAcentoSuave = Color '#9cc8ff'
$cTexto = Color '#f4f7ff'
$cTexto2 = Color '#a3b4da'
$cVerde = Color '#3ddc84'
$cRojo = Color '#ff6b6b'
$cAmarillo = Color '#ffc857'
$cViol = Color '#8b5cf6'
$cLogFondo = Color '#040a1f'

$fNormal = New-Object System.Drawing.Font('Segoe UI', 10)
$fDesc = New-Object System.Drawing.Font('Segoe UI', 9.5)
$fChica = New-Object System.Drawing.Font('Segoe UI', 9)
$fNegrita = New-Object System.Drawing.Font('Segoe UI Semibold', 10)
$fSub = New-Object System.Drawing.Font('Segoe UI Semibold', 11.5)
$fTitulo = New-Object System.Drawing.Font('Segoe UI Semibold', 15)
$fGrande = New-Object System.Drawing.Font('Segoe UI Semibold', 17)
$fEnorme = New-Object System.Drawing.Font('Segoe UI Semibold', 30)
$fLog = New-Object System.Drawing.Font('Consolas', 9)
$fIconos = $null
try {
    $hay = (New-Object System.Drawing.Text.InstalledFontCollection).Families | Where-Object { $_.Name -eq 'Segoe MDL2 Assets' }
    if ($hay) { $fIconos = New-Object System.Drawing.Font('Segoe MDL2 Assets', 14) }
} catch {}

$FlagsTexto = [System.Windows.Forms.TextFormatFlags]'VerticalCenter, Left, EndEllipsis, NoPrefix, SingleLine'
$FlagsCentro = [System.Windows.Forms.TextFormatFlags]'VerticalCenter, HorizontalCenter, WordBreak, NoPrefix'

# Pinceles guardados para no crearlos a cada rato
$script:Pinceles = @{}
function Pincel($color) {
    $k = $color.ToArgb()
    if (-not $script:Pinceles.ContainsKey($k)) { $script:Pinceles[$k] = New-Object System.Drawing.SolidBrush($color) }
    return $script:Pinceles[$k]
}

function Ruta-Redonda([float]$x, [float]$y, [float]$w, [float]$h, [float]$rad) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = [Math]::Min($rad * 2, [Math]::Min($w, $h))
    if ($d -le 0) { $p.AddRectangle((New-Object System.Drawing.RectangleF($x, $y, $w, $h))); return $p }
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}

function Doble-Buffer($c) {
    [System.Windows.Forms.Control].GetProperty('DoubleBuffered', [System.Reflection.BindingFlags]'NonPublic,Instance').SetValue($c, $true, $null)
}

# ==========================================================
#   Temas de color (metal mate, tipo aluminio anodizado)
# ==========================================================
$Temas = [ordered]@{
    'Azul' = @('#2f7bff', '#5a9bff', '#9cc8ff')
    'Violeta' = @('#7c5cff', '#a77bff', '#c3b4ff')
    'Celeste' = @('#0ea5c6', '#2cc6e4', '#9fe7f5')
    'Verde'   = @('#1fa855', '#3dcc75', '#a6efc2')
    'Rojo'    = @('#e0403f', '#f26b6a', '#ffb0ae')
    'Naranja' = @('#ea6a12', '#fb8c3c', '#ffc694')
    'Dorado'  = @('#c4961a', '#e2b84a', '#f2dc9c')
    'Rosa'    = @('#d9408c', '#f064ab', '#f9b6d7')
    'Grafito' = @('#7d8798', '#a6afbd', '#d3d8e0')
}
$cAcento2 = Color '#5a9bff'
$script:TemaActual = 'Azul'

function Aclarar($c, [int]$n) { return [System.Drawing.Color]::FromArgb($c.A, [Math]::Max(0, [Math]::Min(255, $c.R + $n)), [Math]::Max(0, [Math]::Min(255, $c.G + $n)), [Math]::Max(0, [Math]::Min(255, $c.B + $n))) }
# Texto que se lea bien sobre un color (blanco o casi negro)
function Texto-Sobre($c) {
    $lum = (0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B)
    if ($lum -gt 165) { return (Color '#14161c') } else { return [System.Drawing.Color]::White }
}
# Relleno metalizado mate: degradé suave de arriba a abajo y un borde de luz muy sutil
function Pintar-Metal($g, $ruta, [float]$y, [float]$h, $base, [int]$luz = 14) {
    $rect = New-Object System.Drawing.RectangleF(0, $y, 10, [Math]::Max(1, $h))
    $grad = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, (Aclarar $base $luz), (Aclarar $base (-[int]($luz * 0.8))), [single]90)
    $g.FillPath($grad, $ruta)
    $grad.Dispose()
    $lapiz = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(26, 255, 255, 255), 1)
    $g.DrawPath($lapiz, $ruta)
    $lapiz.Dispose()
}

# Color de fondo real detrás de un control (saltea los transparentes)
function Fondo-De($s) {
    $p = $s.Parent
    while ($p -and $p.BackColor.A -lt 255) { $p = $p.Parent }
    if ($p) { return $p.BackColor } else { return $cFondo }
}

# Botón propio: esquinas redondeadas, metal mate y brillo al pasar el mouse
$script:EstBtn = @{}
function New-Boton([string]$texto, [int]$w, [int]$h, [bool]$principal = $false) {
    $b = New-Object System.Windows.Forms.UserControl
    Doble-Buffer $b
    $b.Size = New-Object System.Drawing.Size($w, $h)
    $b.Text = $texto
    $b.Font = $fNormal
    $b.Cursor = [System.Windows.Forms.Cursors]::Hand
    $script:EstBtn[$b] = @{ P = $principal; C = $null; Hover = $false; Abajo = $false }
    $b.Add_Paint({ param($s, $e) Pintar-Boton $s $e.Graphics })
    $b.Add_MouseEnter({ $script:EstBtn[$this].Hover = $true; $this.Invalidate() })
    $b.Add_MouseLeave({ $script:EstBtn[$this].Hover = $false; $script:EstBtn[$this].Abajo = $false; $this.Invalidate() })
    $b.Add_MouseDown({ $script:EstBtn[$this].Abajo = $true; $this.Invalidate() })
    $b.Add_MouseUp({ $script:EstBtn[$this].Abajo = $false; $this.Invalidate() })
    $b.Add_TextChanged({ $this.Invalidate() })
    $b.Add_Resize({ $this.Invalidate() })
    Estilo-Boton $b $principal
    return $b
}
function Estilo-Boton($b, [bool]$principal, $color = $null) {
    if (-not $script:EstBtn.ContainsKey($b)) { return }
    $st = $script:EstBtn[$b]
    $st.P = $principal
    $st.C = $color
    if ($principal -or $color) { $b.Font = $fNegrita } else { $b.Font = $fNormal }
    $b.Invalidate()
}
function Pintar-Boton($s, $g) {
    $st = $script:EstBtn[$s]
    $g.SmoothingMode = 'AntiAlias'
    $g.Clear((Fondo-De $s))
    $w = $s.ClientSize.Width; $h = $s.ClientSize.Height
    if ($w -lt 4 -or $h -lt 4) { return }
    $ruta = Ruta-Redonda 0.5 0.5 ($w - 1.5) ($h - 1.5) 9
    $extra = 0
    if ($st.Hover) { $extra = 16 }
    if ($st.Abajo) { $extra = -14 }
    if ($st.C) {
        $base = Aclarar $st.C $extra
        Pintar-Metal $g $ruta 0 $h $base 16
        $txtCol = Texto-Sobre $base
    } elseif ($st.P) {
        $base = Aclarar $cAcento $extra
        Pintar-Metal $g $ruta 0 $h $base 20
        $txtCol = Texto-Sobre $base
    } else {
        $base = $cPanel2
        if ($st.Hover) { $base = $cHover }
        Pintar-Metal $g $ruta 0 $h $base 10
        if ($st.Hover) {
            $lapiz = New-Object System.Drawing.Pen($cAcento, 1)
            $g.DrawPath($lapiz, $ruta)
            $lapiz.Dispose()
        }
        $txtCol = $cTexto
    }
    $ruta.Dispose()
    $avail = $w - 12
    $font = $s.Font
    if ($avail -gt 24 -and [System.Windows.Forms.TextRenderer]::MeasureText($g, $s.Text, $font, (New-Object System.Drawing.Size([int]$avail, $h)), [System.Windows.Forms.TextFormatFlags]'SingleLine').Width -gt $avail) {
        $key = [string]$s.Text + '|' + $avail
        if ($st.FitKey -ne $key) {
            $st.FitKey = $key
            $ff = $null
            for ($fs = $font.Size - 0.5; $fs -ge 7.5; $fs -= 0.5) {
                $cand = New-Object System.Drawing.Font($font.FontFamily, [single]$fs, $font.Style)
                if ([System.Windows.Forms.TextRenderer]::MeasureText($g, $s.Text, $cand, (New-Object System.Drawing.Size([int]$avail, $h)), [System.Windows.Forms.TextFormatFlags]'SingleLine').Width -le $avail) { $ff = $cand; break }
                $cand.Dispose()
            }
            $st.FitFont = $ff
        }
        if ($st.FitFont) { $font = $st.FitFont }
    } else { $st.FitKey = $null }
    [System.Windows.Forms.TextRenderer]::DrawText($g, $s.Text, $font, (New-Object System.Drawing.Rectangle(6, 0, ($w - 12), $h)), $txtCol, [System.Windows.Forms.TextFormatFlags]'VerticalCenter, HorizontalCenter, EndEllipsis, NoPrefix, SingleLine')
}

# Tarjeta redondeada con metal mate oscuro (fondo de cada fila)
function Pintar-Tarjeta($s, $g, $col = $null) {
    $g.SmoothingMode = 'AntiAlias'
    $g.Clear((Fondo-De $s))
    if (-not $col) { $col = $s.BackColor }
    $ruta = Ruta-Redonda 0.5 0.5 ($s.Width - 1.5) ($s.Height - 1.5) 12
    Pintar-Metal $g $ruta 0 $s.Height $col 8
    $ruta.Dispose()
}
function New-Tarjeta($padre, [int]$y, [int]$h) {
    $c = New-Object System.Windows.Forms.Panel
    Doble-Buffer $c
    $c.BackColor = $cPanel
    $c.Location = New-Object System.Drawing.Point(0, $y)
    $c.Size = New-Object System.Drawing.Size(400, $h)
    $c.Add_Paint({ param($s, $e) Pintar-Tarjeta $s $e.Graphics })
    $c.Add_Resize({ $this.Invalidate() })
    $padre.Controls.Add((Reg $c 'full'))
    return $c
}

function New-Texto([string]$texto, [int]$x, [int]$y, [int]$w, [int]$h, $fuente, $color) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $texto
    $l.Location = New-Object System.Drawing.Point($x, $y)
    $l.Size = New-Object System.Drawing.Size($w, $h)
    $l.Font = $fuente
    $l.ForeColor = $color
    $l.BackColor = [System.Drawing.Color]::Transparent
    $l.UseMnemonic = $false
    return $l
}

# ==========================================================
#   Acomodo automático: todo se estira según el tamaño de la ventana
# ==========================================================
$script:Layout = New-Object System.Collections.ArrayList
# W: 'full' (hasta el borde derecho), 'h0' / 'h1' (mitad izquierda / derecha)
# Abajo: distancia desde abajo (0 = no). Llenar: dejar ese espacio abajo y ocupar el resto (-1 = no)
function Reg($c, [string]$w = '', [int]$abajo = 0, [int]$llenar = -1, [int]$der = 0) {
    [void]$script:Layout.Add(@{ C = $c; W = $w; Abajo = $abajo; Llenar = $llenar; Der = $der })
    return $c
}
function Aplicar-Layout {
    foreach ($e in $script:Layout) {
        $c = $e.C
        $p = $c.Parent
        if (-not $p -or -not $p.Visible) { continue }
        $W = $p.ClientSize.Width
        $H = $p.ClientSize.Height
        switch ($e.W) {
            'full' { $c.Width = [Math]::Max(40, $W - $c.Left - $e.Der) }
            'h0' { $c.Left = 0; $c.Width = [int](($W - 10) / 2) }
            'h1' { $c.Width = [int](($W - 10) / 2); $c.Left = $W - $c.Width }
            'der' { $c.Left = [Math]::Max(0, $W - $c.Width - $e.Der) }
        }
        if ($e.Abajo -gt 0) { $c.Top = [Math]::Max(0, $H - $e.Abajo) }
        if ($e.Llenar -ge 0) { $c.Height = [Math]::Max(60, $H - $c.Top - $e.Llenar) }
    }
}

# ==========================================================
#   Lista propia (con casillas, estado de color y barra de desplazamiento con estilo de la app)
# ==========================================================
function New-ListaLinda([bool]$checks, [int]$fila = 38, $fuente = $null, [string]$vacio = '') {
    $c = New-Object System.Windows.Forms.UserControl
    $c.BackColor = $cPanel
    if ($fuente) { $c.Font = $fuente } else { $c.Font = $fNormal }
    Doble-Buffer $c
    $c.Tag = @{
        Items = (New-Object System.Collections.ArrayList); Vis = (New-Object System.Collections.ArrayList)
        Filtro = $null; Scroll = 0.0; Fila = $fila; Checks = $checks; Hover = -1
        Arrastre = $false; ArrY = 0; ArrS = 0.0; Vacio = $vacio; SobreBarra = $false
        Log = $false; BtnTodas = $null; AlSoltar = $null
    }
    $c.Add_Paint({ param($s, $e) Pintar-Lista $s $e.Graphics })
    $c.Add_MouseWheel({ param($s, $e) Lista-Desplazar $s (-$e.Delta / 120 * $s.Tag.Fila * 3) })
    $c.Add_MouseEnter({ [void]$this.Focus() })
    $c.Add_MouseLeave({ $this.Tag.Hover = -1; $this.Tag.SobreBarra = $false; $this.Invalidate() })
    $c.Add_MouseUp({ $this.Tag.Arrastre = $false; $this.Invalidate() })
    $c.Add_Resize({ Lista-Ajustar $this; $this.Invalidate() })
    $c.Add_MouseMove({
        param($s, $e)
        $t = $s.Tag
        $h = $s.ClientSize.Height
        if ($t.Arrastre) {
            $b = Lista-Barra $s
            $total = $t.Vis.Count * $t.Fila
            $rango = $h - $b.H
            if ($rango -gt 0) { $t.Scroll = $t.ArrS + ($e.Y - $t.ArrY) * ($total - $h) / $rango }
            Lista-Ajustar $s; $s.Invalidate(); return
        }
        $b = Lista-Barra $s
        $sobre = $b.Hay -and ($e.X -ge $s.ClientSize.Width - 16)
        $hov = -1
        if (-not $sobre) {
            $i = [int][Math]::Floor(($e.Y + $t.Scroll) / $t.Fila)
            if ($i -ge 0 -and $i -lt $t.Vis.Count) { $hov = $i }
        }
        if ($hov -ne $t.Hover -or $sobre -ne $t.SobreBarra) {
            $t.Hover = $hov; $t.SobreBarra = $sobre
            if ($t.Checks -and $hov -ge 0) { $s.Cursor = [System.Windows.Forms.Cursors]::Hand } else { $s.Cursor = [System.Windows.Forms.Cursors]::Default }
            $s.Invalidate()
        }
    })
    $c.Add_MouseDown({
        param($s, $e)
        if ($e.Button -ne 'Left') { return }
        $t = $s.Tag
        $b = Lista-Barra $s
        if ($b.Hay -and $e.X -ge $s.ClientSize.Width - 16) {
            if ($e.Y -ge $b.Y -and $e.Y -le $b.Y + $b.H) { $t.Arrastre = $true; $t.ArrY = $e.Y; $t.ArrS = $t.Scroll }
            elseif ($e.Y -lt $b.Y) { Lista-Desplazar $s (-$s.ClientSize.Height) }
            else { Lista-Desplazar $s ($s.ClientSize.Height) }
            return
        }
        if (-not $t.Checks) { return }
        $i = [int][Math]::Floor(($e.Y + $t.Scroll) / $t.Fila)
        if ($i -ge 0 -and $i -lt $t.Vis.Count) {
            $t.Vis[$i].M = -not $t.Vis[$i].M
            Lista-BotonTodas $s
            $s.Invalidate()
        }
    })
    return $c
}

function Lista-Barra($c) {
    $t = $c.Tag
    $h = $c.ClientSize.Height
    $total = $t.Vis.Count * $t.Fila
    if ($total -le $h -or $h -le 0) { return @{ Hay = $false; Y = 0; H = 0 } }
    $bh = [Math]::Max(36, $h * $h / $total)
    $by = ($h - $bh) * $t.Scroll / ($total - $h)
    return @{ Hay = $true; Y = $by; H = $bh }
}
function Lista-Ajustar($c) {
    $t = $c.Tag
    $max = [Math]::Max(0, $t.Vis.Count * $t.Fila - $c.ClientSize.Height)
    if ($t.Scroll -gt $max) { $t.Scroll = $max }
    if ($t.Scroll -lt 0) { $t.Scroll = 0 }
}
function Lista-Desplazar($c, [double]$d) { $c.Tag.Scroll += $d; Lista-Ajustar $c; $c.Invalidate() }

function Lista-Recalcular($c) {
    $t = $c.Tag
    $t.Vis.Clear()
    foreach ($it in $t.Items) { if ((-not $t.Filtro -or $it.G -eq $t.Filtro -or ($it.G2 -and $it.G2 -eq $t.Filtro)) -and (-not $t.Busca -or ([string]$it.T).IndexOf([string]$t.Busca, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)) { [void]$t.Vis.Add($it) } }
    Lista-Ajustar $c
    Lista-BotonTodas $c
    $c.Invalidate()
}
function Lista-Poner($c, $items) {
    $t = $c.Tag
    $t.Items.Clear()
    foreach ($i in $items) { [void]$t.Items.Add($i) }
    $t.Scroll = 0
    Lista-Recalcular $c
}
function Lista-Filtrar($c, $g) {
    $t = $c.Tag
    foreach ($it in $t.Items) { $it.M = $false }
    $t.Filtro = $g
    $t.Scroll = 0
    Lista-Recalcular $c
}
function Lista-Marcadas($c) {
    $r = @()
    foreach ($it in $c.Tag.Vis) { if ($it.M) { $r += , $it.D } }
    return , $r
}
function Lista-MarcarTodas($c) {
    $t = $c.Tag
    if ($t.Vis.Count -eq 0) { return }
    $todas = $true
    foreach ($it in $t.Vis) { if (-not $it.M) { $todas = $false; break } }
    foreach ($it in $t.Vis) { $it.M = -not $todas }
    Lista-BotonTodas $c
    $c.Invalidate()
}
function Lista-BotonTodas($c) {
    $t = $c.Tag
    if (-not $t.BtnTodas) { return }
    $todas = ($t.Vis.Count -gt 0)
    foreach ($it in $t.Vis) { if (-not $it.M) { $todas = $false; break } }
    if ($todas) { $t.BtnTodas.Text = 'Desmarcar todas' } else { $t.BtnTodas.Text = 'Marcar todas' }
}

# Registro (panel de la derecha): agrega una línea, cortándola si es muy larga
function Lista-Log($c, [string]$linea) {
    $t = $c.Tag
    $color = $cTexto
    if ($linea -match '^\s*(Listo|LISTO)') { $color = $cVerde }
    elseif ($linea -match '(?i)^\s*(error|no se pudo|ojo|no hay)') { $color = $cRojo }
    elseif ($linea -match '^\s{3}') { $color = Color '#c3c8d4' }
    elseif ($linea -match '^-{3,}|^(ANTES|DESPUÉS):?') { $color = $cAcentoSuave }
    # Se mide el ancho real de las letras (cambia según el zoom de Windows)
    if (-not $t.AnchoLetra) { $t.AnchoLetra = [System.Windows.Forms.TextRenderer]::MeasureText(('M' * 40), $c.Font, (New-Object System.Drawing.Size(9999, 99)), [System.Windows.Forms.TextFormatFlags]'NoPadding').Width / 40.0 }
    $max = [int][Math]::Max(20, [Math]::Floor(($c.ClientSize.Width - 48) / $t.AnchoLetra) - 1)
    $sangria = ''
    if ($linea -match '^(\s+)') { $sangria = $matches[1] + '  ' }
    $resto = $linea
    $primera = $true
    do {
        $corte = $resto
        if ($resto.Length -gt $max) {
            $pos = $resto.LastIndexOf(' ', $max)
            if ($pos -lt [int]($max / 2)) { $pos = $max }
            $corte = $resto.Substring(0, $pos)
            $resto = $sangria + $resto.Substring($pos).TrimStart()
        } else { $resto = '' }
        [void]$t.Items.Add(@{ T = $corte; TC = $color })
        $primera = $false
    } while ($resto.Length -gt 0 -and $resto.Trim().Length -gt 0)
    if ($t.Items.Count -gt 4000) { $t.Items.RemoveRange(0, 1000) }
}
function Lista-AlFinal($c) {
    $t = $c.Tag
    $t.Scroll = [Math]::Max(0, $t.Items.Count * $t.Fila - $c.ClientSize.Height)
    $c.Invalidate()
}

function Pintar-Lista($c, $g) {
    $t = $c.Tag
    $g.SmoothingMode = 'AntiAlias'
    $w = $c.ClientSize.Width
    $h = $c.ClientSize.Height
    if ($t.Vis.Count -eq 0) {
        if ($t.Vacio) {
            [System.Windows.Forms.TextRenderer]::DrawText($g, $t.Vacio, $fDesc, (New-Object System.Drawing.Rectangle(24, 0, ($w - 48), $h)), $cTexto2, $FlagsCentro)
        }
        return
    }
    $fila = $t.Fila
    $ini = [int][Math]::Max(0, [Math]::Floor($t.Scroll / $fila))
    $fin = [int][Math]::Min($t.Vis.Count - 1, [Math]::Floor(($t.Scroll + $h) / $fila))
    $b = Lista-Barra $c
    $derecha = $w - 8
    if ($b.Hay) { $derecha = $w - 18 }
    for ($i = $ini; $i -le $fin; $i++) {
        $it = $t.Vis[$i]
        $y = [int]($i * $fila - $t.Scroll)
        if ($t.Checks) {
            if ($it.M) { $g.FillRectangle((Pincel ([System.Drawing.Color]::FromArgb(38, $cAcento))), 0, $y, $w, $fila) }
            elseif ($i -eq $t.Hover) { $g.FillRectangle((Pincel $cPanel2), 0, $y, $w, $fila) }
            $g.FillRectangle((Pincel $cPanel2), 12, ($y + $fila - 1), ($w - 24), 1)
        }
        $x = 12
        if ($t.Checks) {
            $cy = $y + [int](($fila - 18) / 2)
            $ruta = Ruta-Redonda $x $cy 18 18 4
            if ($it.M) {
                $g.FillPath((Pincel $cAcento), $ruta)
                $lapiz = New-Object System.Drawing.Pen((Texto-Sobre $cAcento), 2.2)
                $g.DrawLines($lapiz, [System.Drawing.PointF[]]@((New-Object System.Drawing.PointF(($x + 4.5), ($cy + 9.5))), (New-Object System.Drawing.PointF(($x + 7.8), ($cy + 12.8))), (New-Object System.Drawing.PointF(($x + 13.8), ($cy + 5.8)))))
                $lapiz.Dispose()
            } else {
                $g.FillPath((Pincel $cPanel2), $ruta)
                $lapiz = New-Object System.Drawing.Pen($cBorde, 1.5)
                $g.DrawPath($lapiz, $ruta)
                $lapiz.Dispose()
            }
            $ruta.Dispose()
            $x += 30
        }
        if ($it.ContainsKey('Ico')) {
            if ($it.Ico) { $g.InterpolationMode = 'HighQualityBicubic'; $g.DrawImage($it.Ico, $x, ($y + [int](($fila - 24) / 2)), 24, 24) }
            $x += 32
        }
        $limite = $derecha
        if ($it.E) {
            $sz = [System.Windows.Forms.TextRenderer]::MeasureText($it.E, $fChica)
            $pw = $sz.Width + 14
            $px = $derecha - $pw
            $ruta = Ruta-Redonda $px ($y + [int](($fila - 24) / 2)) $pw 24 12
            $g.FillPath((Pincel ([System.Drawing.Color]::FromArgb(40, $it.C))), $ruta)
            $ruta.Dispose()
            [System.Windows.Forms.TextRenderer]::DrawText($g, $it.E, $fChica, (New-Object System.Drawing.Rectangle($px, $y, $pw, $fila)), $it.C, [System.Windows.Forms.TextFormatFlags]'VerticalCenter, HorizontalCenter, NoPrefix, SingleLine')
            $limite = $px - 10
        }
        $col = $cTexto
        if ($it.TC) { $col = $it.TC }
        [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$it.T, $c.Font, (New-Object System.Drawing.Rectangle($x, $y, [Math]::Max(10, $limite - $x), $fila)), $col, $FlagsTexto)
    }
    if ($b.Hay) {
        $bw = 5
        $bc = $cBorde
        if ($t.SobreBarra -or $t.Arrastre) { $bw = 8; $bc = $cAcento }
        $ruta = Ruta-Redonda ($w - $bw - 5) ($b.Y + 3) $bw ($b.H - 6) ($bw / 2)
        $g.FillPath((Pincel $bc), $ruta)
        $ruta.Dispose()
    }
}

# ==========================================================
#   Botones de opciones (uno elegido a la vez) y pestañas
# ==========================================================
function New-Segmentos($padre, [int]$x, [int]$y, $opciones, [scriptblock]$alElegir, [int]$alto = 36, $dato = $null) {
    $g = @{ Botones = (New-Object System.Collections.ArrayList); Valor = $null; AlElegir = $alElegir; X = $x; Dato = $dato }
    foreach ($o in $opciones) {
        $b = New-Boton $o.Texto 100 $alto
        $b.Location = New-Object System.Drawing.Point($x, $y)
        $b.Tag = @{ G = $g; V = $o.Valor }
        $b.Width = [System.Windows.Forms.TextRenderer]::MeasureText($o.Texto, $fNegrita).Width + 30
        $b.Add_Click({ $tg = $this.Tag; Segmentos-Marcar $tg.G $tg.V; if ($tg.G.AlElegir) { & $tg.G.AlElegir $tg.V $tg.G.Dato } })
        $padre.Controls.Add($b)
        [void]$g.Botones.Add($b)
        $x += $b.Width + 6
    }
    return $g
}
function Segmentos-Marcar($g, $v) {
    $g.Valor = $v
    foreach ($b in $g.Botones) {
        if ($b.Tag.V -eq $v) { Estilo-Boton $b $true } else { Estilo-Boton $b $false }
    }
}
function Segmentos-Textos($g, $textos) {
    $x = $g.X
    foreach ($b in $g.Botones) {
        if ($textos.ContainsKey([string]$b.Tag.V)) { $b.Text = $textos[[string]$b.Tag.V] }
        $b.Width = [System.Windows.Forms.TextRenderer]::MeasureText($b.Text, $fNegrita).Width + 30
        $b.Left = $x
        $x += $b.Width + 6
    }
}

function New-Pestanas($sec, [int]$y, [string[]]$nombres) {
    $p = @{ Botones = @{}; Paneles = @{}; Actual = $null; AlCambiar = $null }
    $linea = New-Object System.Windows.Forms.Panel
    $linea.Location = New-Object System.Drawing.Point(0, ($y + 41))
    $linea.Size = New-Object System.Drawing.Size(300, 1)
    $linea.BackColor = $cBorde
    $sec.Controls.Add($linea)
    $null = Reg $linea 'full'
    $ind = New-Object System.Windows.Forms.Panel
    $ind.Height = 3
    $ind.BackColor = $cAcento
    $sec.Controls.Add($ind)
    $p.Ind = $ind
    $x = 0
    foreach ($n in $nombres) {
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $n
        $b.Font = $fNegrita
        $b.FlatStyle = 'Flat'
        $b.FlatAppearance.BorderSize = 0
        $b.FlatAppearance.MouseOverBackColor = $cPanel
        $b.FlatAppearance.MouseDownBackColor = $cPanel
        $b.BackColor = $cFondo
        $b.ForeColor = $cTexto2
        $b.UseVisualStyleBackColor = $false
        $b.Cursor = [System.Windows.Forms.Cursors]::Hand
        $b.Size = New-Object System.Drawing.Size(([System.Windows.Forms.TextRenderer]::MeasureText($n, $fNegrita).Width + 26), 40)
        $b.Location = New-Object System.Drawing.Point($x, $y)
        $b.Tag = @{ P = $p; N = $n }
        $b.Add_Click({ Pestana-Mostrar $this.Tag.P $this.Tag.N })
        $sec.Controls.Add($b)
        $p.Botones[$n] = $b
        $x += $b.Width + 4
        $sub = New-Object System.Windows.Forms.Panel
        $sub.Location = New-Object System.Drawing.Point(0, ($y + 56))
        $sub.Size = New-Object System.Drawing.Size(300, 300)
        $sub.BackColor = $cFondo
        $sub.Visible = $false
        $sec.Controls.Add($sub)
        $null = Reg $sub 'full' 0 0
        $p.Paneles[$n] = $sub
        if (-not $script:PanelesPestana) { $script:PanelesPestana = New-Object System.Collections.ArrayList }
        [void]$script:PanelesPestana.Add($sub)
    }
    $ind.BringToFront()
    Pestana-Mostrar $p $nombres[0] $true
    return $p
}
function Pestana-Mostrar($p, [string]$n, [bool]$silencio = $false) {
    foreach ($k in @($p.Paneles.Keys)) { $p.Paneles[$k].Visible = ($k -eq $n) }
    foreach ($k in @($p.Botones.Keys)) {
        $b = $p.Botones[$k]
        if ($k -eq $n) { $b.ForeColor = $cTexto; $p.Ind.Location = New-Object System.Drawing.Point($b.Left, ($b.Bottom - 2)); $p.Ind.Width = $b.Width }
        else { $b.ForeColor = $cTexto2 }
    }
    $p.Actual = $n
    if (-not $silencio) {
        Aplicar-Layout
        if ($script:DespListo) { Refrescar-Desplazables }
        if ($p.AlCambiar) { & $p.AlCambiar $n }
    }
}

# ==========================================================
#   Ventana principal
# ==========================================================
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Optimizador de Celular'
$form.Size = New-Object System.Drawing.Size(1180, 720)
$form.MinimumSize = New-Object System.Drawing.Size(980, 620)
$form.StartPosition = 'CenterScreen'
$form.BackColor = $cFondo
$form.ForeColor = $cTexto
$form.Font = $fNormal
$form.KeyPreview = $true
Doble-Buffer $form

$opciones = New-Object System.Windows.Forms.Panel
$opciones.Dock = 'Fill'
$opciones.Padding = New-Object System.Windows.Forms.Padding(28, 20, 24, 16)
$opciones.BackColor = $cFondo

$actividad = New-Object System.Windows.Forms.Panel
$actividad.Dock = 'Right'
$actividad.Width = 440
$actividad.BackColor = $cPanel
$actividad.Padding = New-Object System.Windows.Forms.Padding(20, 16, 14, 14)

$estadoBar = New-Object System.Windows.Forms.FlowLayoutPanel
$estadoBar.Dock = 'Top'
$estadoBar.Height = 96
$estadoBar.BackColor = $cFondo
$estadoBar.WrapContents = $false
$estadoBar.Padding = New-Object System.Windows.Forms.Padding(24, 12, 10, 6)

$arriba = New-Object System.Windows.Forms.Panel
$arriba.Dock = 'Top'
$arriba.Height = 54
$arriba.BackColor = $cLateral

$lateral = New-Object System.Windows.Forms.Panel
$lateral.Dock = 'Left'
$lateral.Visible = $true
$lateral.Width = 234
$lateral.BackColor = $cLateral

$form.Controls.Add($opciones)
$form.Controls.Add($actividad)
$form.Controls.Add($estadoBar)
$form.Controls.Add($arriba)
$form.Controls.Add($lateral)

# --- Barra de arriba ---
$lblTrabajo = New-Texto '' 24 15 520 26 $fNegrita $cAmarillo
$arriba.Controls.Add($lblTrabajo)
$derecha = New-Object System.Windows.Forms.FlowLayoutPanel
$derecha.Dock = 'Right'
$derecha.Width = 520
$derecha.FlowDirection = 'RightToLeft'
$derecha.WrapContents = $false
$derecha.Padding = New-Object System.Windows.Forms.Padding(0, 10, 16, 0)
$derecha.BackColor = [System.Drawing.Color]::Transparent
$btnReconectar = New-Boton 'Reconectar' 110 34
$btnColor = New-Boton 'Apariencia' 110 34
$btnColor.Visible = $false
$btnColor.Margin = New-Object System.Windows.Forms.Padding(0, 0, 8, 0)
$lblConexion = New-Object System.Windows.Forms.Label
$lblConexion.AutoSize = $false
$lblConexion.Size = New-Object System.Drawing.Size(300, 34)
$lblConexion.TextAlign = 'MiddleRight'
$lblConexion.Font = $fNegrita
$lblConexion.ForeColor = $cTexto2
$derecha.Controls.Add($btnReconectar)
$derecha.Controls.Add($lblConexion)
$lblConexion.BackColor = [System.Drawing.Color]::Transparent
Doble-Buffer $arriba
$arriba.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $r = New-Object System.Drawing.RectangleF(0, 0, 10, $s.Height)
    $grad = New-Object System.Drawing.Drawing2D.LinearGradientBrush($r, (Aclarar $cLateral 10), (Aclarar $cLateral -4), [single]90)
    $g.FillRectangle($grad, 0, 0, $s.Width, $s.Height); $grad.Dispose()
    $r2 = New-Object System.Drawing.RectangleF(0, 0, [Math]::Max(1, $s.Width), 2)
    $grad2 = New-Object System.Drawing.Drawing2D.LinearGradientBrush($r2, $cAcento, [System.Drawing.Color]::FromArgb(0, $cAcento), [single]0)
    $g.FillRectangle($grad2, 0, ($s.Height - 2), $s.Width, 2); $grad2.Dispose()
})
$arriba.Add_Resize({ $this.Invalidate() })
$arriba.Controls.Add($derecha)

# --- Arriba a la izquierda: menú (☰) y volver a la pantalla de inicio ---
function New-BotonBarra([int]$codigo, [string]$texto, [int]$x, [int]$w) {
    $b = New-Object System.Windows.Forms.Panel
    $b.Location = New-Object System.Drawing.Point($x, 9)
    $b.Size = New-Object System.Drawing.Size($w, 36)
    $b.BackColor = [System.Drawing.Color]::Transparent
    $b.Cursor = [System.Windows.Forms.Cursors]::Hand
    $b.Tag = @{ C = $codigo; T = $texto; H = $false; Activo = $false }
    Doble-Buffer $b
    $b.Add_Paint({
        param($s, $e)
        $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
        if ($s.Tag.H -or $s.Tag.Activo) {
            $r = Ruta-Redonda 0 0 ($s.Width - 1) ($s.Height - 1) 10
            $g.FillPath((Pincel $cHover), $r)
            $lp = New-Object System.Drawing.Pen($cAcentoSuave, 1)
            $g.DrawPath($lp, $r); $lp.Dispose(); $r.Dispose()
        }
        $fi = $fIconos; $ic = [string][char]$s.Tag.C
        if (-not $fi) { $fi = $fNegrita; $ic = '='; if ($s.Tag.T) { $ic = '<' } }
        $fl = [System.Windows.Forms.TextFormatFlags]'VerticalCenter, HorizontalCenter, NoPrefix'
        if ($s.Tag.T) {
            [System.Windows.Forms.TextRenderer]::DrawText($g, $ic, $fi, (New-Object System.Drawing.Rectangle(8, 0, 26, $s.Height)), $cAcentoSuave, $fl)
            [System.Windows.Forms.TextRenderer]::DrawText($g, $s.Tag.T, $fNegrita, (New-Object System.Drawing.Rectangle(34, 0, ($s.Width - 40), $s.Height)), $cTexto, $fl)
        } else {
            [System.Windows.Forms.TextRenderer]::DrawText($g, $ic, $fi, (New-Object System.Drawing.Rectangle(0, 0, $s.Width, $s.Height)), $cTexto, $fl)
        }
    })
    $b.Add_MouseEnter({ $this.Tag.H = $true; $this.Invalidate() })
    $b.Add_MouseLeave({ $this.Tag.H = $false; $this.Invalidate() })
    $arriba.Controls.Add($b)
    return $b
}
$btnHamb = New-BotonBarra 0xE700 '' 14 44
$btnHamb.Visible = $false
$lblTrabajo.Left = 18
$lblTrabajo.Width = 440
function Ubicar-Menu { }
function Cerrar-Menu { }
function Alternar-Menu { }
$btnHamb.Add_Click({ Alternar-Menu })
$lateral.Add_Paint({
    param($s, $e)
    $lp = New-Object System.Drawing.Pen($cBorde, 1)
    $e.Graphics.DrawLine($lp, ($s.Width - 1), 0, ($s.Width - 1), $s.Height); $lp.Dispose()
})


# --- Menú de la izquierda ---
$secciones = @{}
$botonesMenu = @{}
$logo = New-Object System.Windows.Forms.Panel
$logo.Dock = 'Top'
$logo.Height = 84
$logo.BackColor = $cLateral
Doble-Buffer $logo
$logo.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = 'AntiAlias'
    $ruta = Ruta-Redonda 20 28 44 44 12
    Pintar-Metal $g $ruta 28 44 $cAcento 22
    $ruta.Dispose()
    $ic = 'OC'; $fi = $fNegrita
    if ($fIconos) { $ic = [string][char]0xE80F; $fi = $fIconos }
    [System.Windows.Forms.TextRenderer]::DrawText($g, $ic, $fi, (New-Object System.Drawing.Rectangle(20, 26, 44, 44)), (Texto-Sobre $cAcento), [System.Windows.Forms.TextFormatFlags]'VerticalCenter, HorizontalCenter, NoPrefix')
    [System.Windows.Forms.TextRenderer]::DrawText($g, 'Optimizador', $fSub, (New-Object System.Drawing.Point(74, 28)), $cTexto)
    [System.Windows.Forms.TextRenderer]::DrawText($g, '- Celular', $fDesc, (New-Object System.Drawing.Point(75, 50)), $cAcentoSuave)
})
$logo.Cursor = [System.Windows.Forms.Cursors]::Hand
$logo.Add_Click({ if ($script:VolverInicio) { & $script:VolverInicio } })

$menu = @(
    @('#GENERAL', 0), @('Resumen', 0xE9D9), @('Velocidad', 0xE945), @('Batería', 0xEBA7),
    @('#MANTENIMIENTO', 0), @('Apps', 0xE71D), @('Espacio', 0xEDA2), @('Fotos y videos', 0xEB9F), @('Herramientas', 0xE90F),
    @('#TU DÍA', 0), @('Productividad', 0xE823), @('Bloqueo', 0xE72E),
    @('#PERSONALIZACIÓN', 0), @('Apariencia', 0xE790)
)
function Elegir-Menu([string]$n) {
    if ($n -like '#*') { return }
    if ($n -eq 'Apariencia') { Abrir-Apariencia; return }
    Mostrar-Seccion $n
}
$script:MenuHover = $null
$script:menuItems = @()
$script:menuOff = 0
$script:menuH = 0

$menuBox = New-Object System.Windows.Forms.Panel
$menuBox.Dock = 'Fill'
$menuBox.BackColor = $cLateral
Doble-Buffer $menuBox
$lateral.Controls.Add($menuBox)

$menuBar = New-Object System.Windows.Forms.Panel
$menuBar.Width = 4
$menuBar.BackColor = $cAcentoSuave
$menuBar.Visible = $false
$menuBox.Controls.Add($menuBar)

function Menu-Scroll([int]$delta) {
    $vis = $menuBox.ClientSize.Height
    if ($vis -lt 10) { return }
    $max = [Math]::Max(0, $script:menuH - $vis)
    $script:menuOff = [Math]::Max(0, [Math]::Min($max, $script:menuOff + $delta))
    $w = $menuBox.ClientSize.Width
    foreach ($mi in $script:menuItems) { $mi.C.Top = $mi.Y - $script:menuOff; $mi.C.Width = $w }
    if ($max -gt 0) {
        $bh = [Math]::Max(30, [int]($vis * $vis / $script:menuH))
        $menuBar.SetBounds(($w - 5), [int](($vis - $bh) * $script:menuOff / $max), 4, $bh)
        $menuBar.Visible = $true; $menuBar.BringToFront()
    } else { $menuBar.Visible = $false }
}
$menuBox.Add_MouseWheel({ param($s, $e) Menu-Scroll ([int](-$e.Delta / 120 * 44)) })
$menuBox.Add_Resize({ Menu-Scroll 0 })

$yMenu = 8
foreach ($par in $menu) {
    $n = $par[0]
    if ($n -like '#*') {
        $h = New-Object System.Windows.Forms.Panel
        $h.SetBounds(0, $yMenu, 232, 26); $h.BackColor = $cLateral
        $h.Tag = $n.Substring(1)
        Doble-Buffer $h
        $h.Add_Paint({ param($s, $e)
            [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, [string]$s.Tag, $fChica, (New-Object System.Drawing.Rectangle(28, 8, 200, 16)), (Aclarar $cTexto2 -30), [System.Windows.Forms.TextFormatFlags]'NoPrefix')
        })
        $h.Add_MouseWheel({ param($s, $e) Menu-Scroll ([int](-$e.Delta / 120 * 44)) })
        $menuBox.Controls.Add($h)
        $script:menuItems += , @{ C = $h; Y = $yMenu }
        $yMenu += 26
        continue
    }
    $it = New-Object System.Windows.Forms.Panel
    $it.SetBounds(0, $yMenu, 232, 44)
    $it.BackColor = $cLateral
    $it.Cursor = [System.Windows.Forms.Cursors]::Hand
    Doble-Buffer $it
    $it.Add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.SmoothingMode = 'AntiAlias'
        $n = $s.Tag
        if ($script:SeccionActual -eq $n) {
            $ruta = Ruta-Redonda 10 3 ($s.Width - 20) ($s.Height - 6) 10
            Pintar-Metal $g $ruta 3 ($s.Height - 6) $cPanel2 12
            $ruta.Dispose()
            $barraM = Ruta-Redonda 10 11 4 ($s.Height - 22) 2
            $g.FillPath((Pincel $cAcento), $barraM); $barraM.Dispose()
        } elseif ($script:MenuHover -eq $n) {
            $ruta = Ruta-Redonda 10 3 ($s.Width - 20) ($s.Height - 6) 10
            $g.FillPath((Pincel $cPanel), $ruta); $ruta.Dispose()
        }
    })
    $ico = New-Texto '' 26 0 30 44 $fNormal $cTexto2
    if ($fIconos) { $ico.Text = [string][char]$par[1]; $ico.Font = $fIconos }
    $ico.TextAlign = 'MiddleLeft'
    $txt = New-Texto $n 60 0 150 44 $fSub $cTexto2
    $txt.TextAlign = 'MiddleLeft'
    $it.Controls.Add($ico)
    $it.Controls.Add($txt)
    foreach ($ctl in @($it, $ico, $txt)) {
        $ctl.Tag = $n
        $ctl.Cursor = [System.Windows.Forms.Cursors]::Hand
        $ctl.Add_Click({ Elegir-Menu $this.Tag })
        $ctl.Add_MouseEnter({ $script:MenuHover = $this.Tag; $botonesMenu[$this.Tag].P.Invalidate() })
        $ctl.Add_MouseLeave({ $script:MenuHover = $null; $botonesMenu[$this.Tag].P.Invalidate() })
        $ctl.Add_MouseWheel({ param($s, $e) Menu-Scroll ([int](-$e.Delta / 120 * 44)) })
    }
    $menuBox.Controls.Add($it)
    $script:menuItems += , @{ C = $it; Y = $yMenu }
    $botonesMenu[$n] = @{ P = $it; I = $ico; T = $txt }
    $yMenu += 46
}
$script:menuH = $yMenu + 8

$lateral.Controls.Add($logo)

$pieLateral = New-Object System.Windows.Forms.Panel
$pieLateral.Dock = 'Bottom'
$pieLateral.Height = 64
$pieLateral.BackColor = $cLateral
Doble-Buffer $pieLateral
$pieLateral.Add_Paint({
    param($s, $e)
    $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
    $r = Ruta-Redonda 12 8 ($s.Width - 24) ($s.Height - 18) 10
    $g.FillPath((Pincel $cPanel), $r)
    $lp = New-Object System.Drawing.Pen($cBorde, 1); $g.DrawPath($lp, $r); $lp.Dispose(); $r.Dispose()
    $cy = [int]($s.Height / 2) - 1
    $g.FillEllipse((Pincel $cVerde), 26, ($cy - 4), 8, 8)
    [System.Windows.Forms.TextRenderer]::DrawText($g, 'Todo se puede deshacer', $fNegrita, (New-Object System.Drawing.Point(42, ($cy - 14))), $cTexto, [System.Windows.Forms.TextFormatFlags]'NoPrefix')
    [System.Windows.Forms.TextRenderer]::DrawText($g, 'Cada cambio se vuelve atrás', $fChica, (New-Object System.Drawing.Point(42, ($cy + 2))), $cTexto2, [System.Windows.Forms.TextFormatFlags]'NoPrefix')
})
$lateral.Controls.Add($pieLateral)
$menuBox.SendToBack()
$pieLateral.BringToFront()

# --- Panel de la derecha: lo que está pasando ---
$cabezaAct = New-Object System.Windows.Forms.Panel
$cabezaAct.Dock = 'Top'
$cabezaAct.Height = 182
$cabezaAct.BackColor = $cPanel

$cabezaAct.Controls.Add((New-Texto 'LO QUE ESTÁ PASANDO' 0 0 300 22 $fNegrita $cTexto2))
$lblPct = New-Texto '' 0 18 150 50 $fEnorme $cTexto
$cabezaAct.Controls.Add($lblPct)
$lblFalta = New-Texto '' 150 34 250 28 $fSub $cAcentoSuave
$cabezaAct.Controls.Add($lblFalta)
$lblTiempo = New-Texto '' 0 64 400 22 $fNormal $cTexto2
$cabezaAct.Controls.Add($lblTiempo)
$barra = New-Object System.Windows.Forms.Panel
$barra.Location = New-Object System.Drawing.Point(0, 92)
$barra.Size = New-Object System.Drawing.Size(400, 14)
$barra.BackColor = $cPanel2
Doble-Buffer $barra
$barra.Add_Paint({
    param($s, $e)
    $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
    $g.Clear($cPanel)
    $ruta = Ruta-Redonda 0 0 ($s.Width - 1) ($s.Height - 1) 7
    $g.FillPath((Pincel $cPanel2), $ruta); $ruta.Dispose()
})
$relleno = New-Object System.Windows.Forms.Panel
$relleno.Height = 14
$relleno.Width = 0
$relleno.Location = New-Object System.Drawing.Point(0, 0)
$relleno.BackColor = $cAcento
Doble-Buffer $relleno
$relleno.Add_Paint({
    param($s, $e)
    $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
    $g.Clear($cPanel2)
    if ($s.Width -lt 3) { return }
    $col = $cAcento
    if ($s.BackColor.ToArgb() -eq $cVerde.ToArgb()) { $col = $cVerde }
    $ruta = Ruta-Redonda 0 0 ($s.Width - 1) ($s.Height - 1) 7
    Pintar-Metal $g $ruta 0 $s.Height $col 26
    $ruta.Dispose()
})
$relleno.Add_Resize({ $this.Invalidate() })
$relleno.Add_BackColorChanged({ $this.Invalidate() })
$barra.Controls.Add($relleno)
$cabezaAct.Controls.Add($barra)
$lblPaso = New-Texto 'Elegí una opción del menú de arriba a la izquierda.' 0 114 400 44 $fSub $cTexto
$cabezaAct.Controls.Add($lblPaso)
$lblRegistro = New-Texto 'Detalle' 0 160 48 20 $fChica $cTexto2
$cabezaAct.Controls.Add($lblRegistro)
$btnCopiar = New-Boton 'Copiar' 76 24
$btnCopiar.Font = $fChica
$btnCopiar.Location = New-Object System.Drawing.Point(280, 156)
$cabezaAct.Controls.Add($btnCopiar)

$txtLog = New-ListaLinda $false 20 $fLog ''
$txtLog.BackColor = $cLogFondo
$txtLog.Dock = 'Fill'
$txtLog.Tag.Log = $true
$txtLog.Tag.Vis = $txtLog.Tag.Items

$actividad.Controls.Add($txtLog)
$actividad.Controls.Add($cabezaAct)

function Log-Pantalla([string]$t) { Lista-Log $txtLog $t; Lista-AlFinal $txtLog }

function On-Dash { return ($script:SeccionActual -eq 'Resumen' -and $pestInicio -and $pestInicio.Actual -eq 'Estado') }
function Estado-Visible {
    $estadoBar.Visible = ($form.ClientSize.Height -ge 760 -and -not (On-Dash))
}
function Ajustar-Derecha {
    $actividad.Visible = -not (On-Dash)
    Estado-Visible
}
function Ajustar-Tamanos {
    $resto = $form.ClientSize.Width
    Estado-Visible
    if ($lateral.Visible) { Ubicar-Menu }
    $actividad.Width = [Math]::Max(285, [int]($resto * 0.31))
    $ancho = $actividad.Width - $actividad.Padding.Left - $actividad.Padding.Right
    $barra.Width = $ancho
    $lblPaso.Width = $ancho
    $lblFalta.Width = $ancho - 150
    $lblTiempo.Width = $ancho
    $btnCopiar.Left = $ancho - $btnCopiar.Width
    Aplicar-Layout
    if ($script:DespListo) { Refrescar-Desplazables }
    if ($capa.Visible) { $capa.Size = $form.ClientSize; Centrar-Capa }
    if ($capaColor.Visible) { $capaColor.Size = $form.ClientSize; $cardColor.Left = [int](($capaColor.Width - $cardColor.Width) / 2); $cardColor.Top = [int](($capaColor.Height - $cardColor.Height) / 2) }
    if (On-Dash) { Lay-Inicio }
}

# ==========================================================
#   Ayudantes para armar secciones
# ==========================================================
function Nueva-Seccion([string]$nombre, [string]$titulo, [string]$desc) {
    $p = New-Object System.Windows.Forms.Panel
    $p.Dock = 'Fill'
    $p.BackColor = $cFondo
    $p.Visible = $false
    $opciones.Controls.Add($p)
    $p.Controls.Add((Reg (New-Texto $titulo 0 0 400 34 $fTitulo $cTexto) 'full'))
    $p.Controls.Add((Reg (New-Texto $desc 0 36 400 24 $fDesc $cTexto2) 'full'))
    $secciones[$nombre] = $p
    return $p
}

function Agregar-Subtitulo($panel, [int]$y, [string]$texto) {
    $panel.Controls.Add((Reg (New-Texto $texto 0 $y 400 26 $fSub $cAcentoSuave) 'full'))
}

function Agregar-Nota($panel, [int]$y, [string]$texto, [int]$alto = 40) {
    $panel.Controls.Add((Reg (New-Texto $texto 0 $y 400 $alto $fDesc $cTexto2) 'full'))
}

# Fila: botón a la izquierda y explicación a la derecha
function Agregar-Fila($panel, [int]$y, [string]$texto, [string]$desc, [scriptblock]$tarea = $null) {
    $card = New-Tarjeta $panel $y 52
    $b = New-Boton $texto 210 40
    $b.Location = New-Object System.Drawing.Point(6, 6)
    if ($tarea) {
        $b.Tag = $tarea
        $b.Add_Click({ $null = Iniciar-Tarea $this.Tag })
    }
    $card.Controls.Add($b)
    $l = New-Texto $desc 230 0 300 52 $fDesc $cTexto2
    $l.TextAlign = 'MiddleLeft'
    $card.Controls.Add((Reg $l 'full' 0 -1 12))
    return $b
}

# Fila con interruptor: muestra si está activado y se prende o apaga con un clic
$script:Inter = @{}
$InfoOpciones = @{
    pantalla = @{ P = 'Muchos celulares bajan la pantalla a 60 Hz para ahorrar batería.'; G = 'Todo se ve más fluido al deslizar y en los juegos.'; R = 'Gasta más batería.' }
    blur = @{ P = 'El desenfoque de fondo en los menús es un efecto estético.'; G = 'Menos trabajo para el celular: los menús se abren más ágiles.'; R = 'Los menús se ven sin el efecto borroso. Nada más.' }
    noche = @{ P = 'El celular viene en modo claro por costumbre.'; G = 'Descansa la vista de noche y, en pantallas AMOLED, ahorra batería.'; R = 'Algunas apps se ven distinto.' }
    juego = @{ P = 'El celular cambia la velocidad del procesador todo el tiempo para ahorrar batería y no calentarse.'; G = 'El procesador trabaja parejo: menos bajones de FPS.'; R = 'Gasta más batería y calienta un poco más. Se apaga solo al reiniciar el celular.' }
    busquedas = @{ P = 'El WiFi y el Bluetooth buscan redes y aparatos aunque estén apagados, para mejorar la ubicación.'; G = 'Ahorra batería y mejora la privacidad.'; R = 'La ubicación puede ser un poco menos precisa adentro de lugares cerrados.' }
    oscurotodo = @{ P = 'Android solo pone oscuras las apps que tienen su propio modo oscuro. Las demás quedan claras.'; G = 'Todas las apps se ven oscuras: descansa la vista de noche y ahorra batería en pantallas AMOLED.'; R = 'Algunas apps pueden verse con colores raros o con fotos e íconos invertidos. Se apaga solo al reiniciar el celular.' }
    dnd = @{ P = 'El celular te avisa todo con sonido y vibración.'; G = 'Nada te interrumpe.'; R = 'Te podés perder llamadas o mensajes. Las alarmas siguen sonando.' }
}

# ==========================================================
#   Botón ⓘ: explicación completa de cada opción
# ==========================================================
$script:InfoCtrls = New-Object System.Collections.ArrayList
$capaInfo = New-Object System.Windows.Forms.Panel
$capaInfo.BackColor = $cLogFondo
$capaInfo.Visible = $false
$cardInfo = New-Object System.Windows.Forms.Panel
$cardInfo.BackColor = $cPanel
Doble-Buffer $cardInfo
$cardInfo.Add_Paint({ param($s, $e) Pintar-Tarjeta $s $e.Graphics })
$capaInfo.Controls.Add($cardInfo)
$btnInfoOk = New-Boton 'Entendido' 160 40 $true
$cardInfo.Controls.Add($btnInfoOk)
$btnInfoOk.Add_Click({ $capaInfo.Visible = $false })
$capaInfo.Add_Click({ $capaInfo.Visible = $false })
$form.Controls.Add($capaInfo)
$form.Add_KeyDown({ param($s, $e) if ($capaInfo.Visible -and $e.KeyCode -eq 'Escape') { $capaInfo.Visible = $false } })
function Mostrar-Info([string]$clave) {
    if (-not $InfoOpciones.ContainsKey($clave)) { return }
    $i = $InfoOpciones[$clave]
    foreach ($c in @($script:InfoCtrls)) { $cardInfo.Controls.Remove($c); $c.Dispose() }
    $script:InfoCtrls.Clear()
    $w = 580; $x = 28; $tw = $w - 2 * $x; $y = 22
    $titulo = [string]$script:Inter[$clave].Titulo
    $fl = [System.Windows.Forms.TextFormatFlags]'WordBreak'
    $h = [System.Windows.Forms.TextRenderer]::MeasureText($titulo, $fSub, (New-Object System.Drawing.Size($tw, 2000)), $fl).Height + 4
    $l = New-Texto $titulo $x $y $tw $h $fSub $cTexto; $cardInfo.Controls.Add($l); [void]$script:InfoCtrls.Add($l); $y += $h + 12
    foreach ($par in @(@('Para qué sirve y por qué viene así', $i.P), @('Qué ganás al prenderlo', $i.G), @('Qué puede pasar', $i.R))) {
        $l = New-Texto $par[0] $x $y $tw 22 $fNegrita $cAcentoSuave; $cardInfo.Controls.Add($l); [void]$script:InfoCtrls.Add($l); $y += 24
        $h = [System.Windows.Forms.TextRenderer]::MeasureText([string]$par[1], $fDesc, (New-Object System.Drawing.Size($tw, 2000)), $fl).Height + 4
        $l = New-Texto ([string]$par[1]) $x $y $tw $h $fDesc $cTexto; $cardInfo.Controls.Add($l); [void]$script:InfoCtrls.Add($l); $y += $h + 14
    }
    $btnInfoOk.Location = New-Object System.Drawing.Point(($w - $x - 160), ($y + 4))
    $cardInfo.Size = New-Object System.Drawing.Size($w, ($y + 66))
    $capaInfo.Location = New-Object System.Drawing.Point(0, 0)
    $capaInfo.Size = $form.ClientSize
    $cardInfo.Left = [int](($capaInfo.Width - $cardInfo.Width) / 2)
    $cardInfo.Top = [int](($capaInfo.Height - $cardInfo.Height) / 2)
    $capaInfo.Visible = $true
    $capaInfo.BringToFront()
}
function Nuevo-BotonInfo($card, [string]$clave) {
    $b = New-Object System.Windows.Forms.Panel
    $b.Size = New-Object System.Drawing.Size(30, 30)
    $b.Top = 14
    $b.Cursor = [System.Windows.Forms.Cursors]::Hand
    $b.Tag = @{ K = $clave; H = $false }
    Doble-Buffer $b
    $b.Add_Paint({
        param($s, $e)
        $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
        $g.Clear($s.Parent.BackColor)
        if ($s.Tag.H) { $g.FillEllipse((Pincel $cHover), 1, 1, ($s.Width - 3), ($s.Height - 3)) }
        $lp = New-Object System.Drawing.Pen($cAcentoSuave, 1.6); $g.DrawEllipse($lp, 2, 2, ($s.Width - 5), ($s.Height - 5)); $lp.Dispose()
        [System.Windows.Forms.TextRenderer]::DrawText($g, 'i', $fNegrita, (New-Object System.Drawing.Rectangle(0, 0, $s.Width, ($s.Height - 1))), $cAcentoSuave, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, NoPrefix')
    })
    $b.Add_MouseEnter({ $this.Tag.H = $true; $this.Invalidate() })
    $b.Add_MouseLeave({ $this.Tag.H = $false; $this.Invalidate() })
    $b.Add_Click({ Mostrar-Info $this.Tag.K })
    $card.Controls.Add((Reg $b 'der' 0 -1 196))
}

function Agregar-Interruptor($panel, [int]$y, [string]$clave, [string]$titulo, [string]$desc, [scriptblock]$alActivar, [scriptblock]$alDesactivar) {
    $card = New-Tarjeta $panel $y 58
    $card.Cursor = [System.Windows.Forms.Cursors]::Hand
    $margen = 190; if ($InfoOpciones.ContainsKey($clave)) { $margen = 244 }
    $t = New-Texto $titulo 16 8 300 22 $fNegrita $cTexto
    $card.Controls.Add((Reg $t 'full' 0 -1 $margen))
    $d = New-Texto $desc 16 30 300 22 $fChica $cTexto2
    $d.AutoEllipsis = $true
    $card.Controls.Add((Reg $d 'full' 0 -1 $margen))
    if ($InfoOpciones.ContainsKey($clave)) { Nuevo-BotonInfo $card $clave }
    $est = New-Texto 'Revisando...' 0 0 110 58 $fNegrita $cTexto2
    $est.TextAlign = 'MiddleRight'
    $card.Controls.Add((Reg $est 'der' 0 -1 76))
    $sw = New-Object System.Windows.Forms.Panel
    $sw.Size = New-Object System.Drawing.Size(54, 30)
    $sw.Top = 14
    $sw.BackColor = $cPanel
    $sw.Cursor = [System.Windows.Forms.Cursors]::Hand
    Doble-Buffer $sw
    $sw.Tag = $clave
    $sw.Add_Paint({
        param($s, $e)
        $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
        $g.Clear($s.Parent.BackColor)
        $on = $script:Inter[$s.Tag].On
        $col = $cBorde
        if ($on -eq $true) { $col = $cAcento }
        $ruta = Ruta-Redonda 1 1 ($s.Width - 3) ($s.Height - 3) 13
        Pintar-Metal $g $ruta 1 ($s.Height - 3) $col 18
        $ruta.Dispose()
        $kx = 4
        if ($on -eq $true) { $kx = $s.Width - 27 }
        $perilla = Ruta-Redonda $kx 4 21 21 10.5
        Pintar-Metal $g $perilla 4 21 (Color '#e9ecf2') 10
        $perilla.Dispose()
    })
    $card.Controls.Add((Reg $sw 'der' 0 -1 14))
    $script:Inter[$clave] = @{ Sw = $sw; Est = $est; On = $null; Si = $alActivar; No = $alDesactivar; Titulo = $titulo }
    foreach ($ctl in @($card, $t, $d, $est, $sw)) {
        $ctl.Tag = $clave
        $ctl.Cursor = [System.Windows.Forms.Cursors]::Hand
        $ctl.Add_Click({
            $it = $script:Inter[$this.Tag]
            $script:ToggleClic = @{ K = $this.Tag; On = ($it.On -ne $true); T = [DateTime]::Now.AddMilliseconds(-50) }
            if ($it.On -eq $true) { & $it.No } else { & $it.Si }
        })
    }
}
function Poner-Interruptor([string]$clave, $on) {
    if (-not $script:Inter.ContainsKey($clave)) { return }
    $it = $script:Inter[$clave]
    $it.On = $on
    if ($on -eq $true) { $it.Est.Text = 'Activado'; $it.Est.ForeColor = $cVerde }
    elseif ($on -eq $false) { $it.Est.Text = 'Desactivado'; $it.Est.ForeColor = $cTexto2 }
    else { $it.Est.Text = 'Sin conexión'; $it.Est.ForeColor = $cTexto2 }
    $it.Sw.Invalidate()
}

# Zona para soltar archivos (con borde punteado)
function New-ZonaSoltar([string]$texto) {
    $z = New-Object System.Windows.Forms.Panel
    $z.BackColor = $cPanel
    $z.AllowDrop = $true
    $z.Cursor = [System.Windows.Forms.Cursors]::Hand
    Doble-Buffer $z
    $z.Tag = @{ Texto = $texto; Encima = $false }
    $z.Add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.SmoothingMode = 'AntiAlias'
        $col = $cBorde
        if ($s.Tag.Encima) { $col = $cAcento; $g.FillRectangle((Pincel ([System.Drawing.Color]::FromArgb(30, $cAcento))), 0, 0, $s.Width, $s.Height) }
        $lapiz = New-Object System.Drawing.Pen($col, 2)
        $lapiz.DashStyle = 'Dash'
        $ruta = Ruta-Redonda 2 2 ($s.Width - 5) ($s.Height - 5) 12
        $g.DrawPath($lapiz, $ruta)
        $ruta.Dispose(); $lapiz.Dispose()
        [System.Windows.Forms.TextRenderer]::DrawText($g, $s.Tag.Texto, $fNormal, (New-Object System.Drawing.Rectangle(20, 0, ($s.Width - 40), $s.Height)), $cTexto, $FlagsCentro)
    })
    $z.Add_Resize({ $this.Invalidate() })
    $z.Add_MouseEnter({ $this.Tag.Encima = $true; $this.Invalidate() })
    $z.Add_MouseLeave({ $this.Tag.Encima = $false; $this.Invalidate() })
    $z.Add_DragEnter({
        param($s, $e)
        if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = 'Copy'; $s.Tag.Encima = $true; $s.Invalidate() }
    })
    $z.Add_DragLeave({ $this.Tag.Encima = $false; $this.Invalidate() })
    return $z
}

# Pestaña de apps: explicación, botones, filtros, lista y dos botones abajo
function Armar-PestanaApps($sub, [string]$desc, $filtros, [string]$txtSi, [string]$txtNo, [string]$vacio, [int]$y0 = 0) {
    $r = @{}
    Agregar-Nota $sub $y0 $desc 42
    $r.Actualizar = New-Boton 'Actualizar lista' 150 36
    $r.Actualizar.Location = New-Object System.Drawing.Point(0, ($y0 + 48))
    $sub.Controls.Add($r.Actualizar)
    $r.Todas = New-Boton 'Marcar todas' 150 36
    $r.Todas.Location = New-Object System.Drawing.Point(158, ($y0 + 48))
    $sub.Controls.Add($r.Todas)
    $r.Lista = New-ListaLinda $true 40 $fNormal $vacio
    $r.Lista.Location = New-Object System.Drawing.Point(0, ($y0 + 136))
    $r.Lista.Tag.BtnTodas = $r.Todas
    $sub.Controls.Add((Reg $r.Lista 'full' 0 56))
    $r.Todas.Tag = $r.Lista
    $r.Todas.Add_Click({ Lista-MarcarTodas $this.Tag })
    $lb = New-Texto 'Buscar:' 322 ($y0 + 48) 56 36 $fDesc $cTexto2
    $lb.TextAlign = 'MiddleLeft'
    $sub.Controls.Add($lb)
    $r.Buscar = New-Object System.Windows.Forms.TextBox
    $r.Buscar.BackColor = $cPanel; $r.Buscar.ForeColor = $cTexto; $r.Buscar.BorderStyle = 'FixedSingle'
    $r.Buscar.Font = New-Object System.Drawing.Font('Segoe UI', 11)
    $r.Buscar.Location = New-Object System.Drawing.Point(380, ($y0 + 51))
    $r.Buscar.Width = 200
    $r.Buscar.Tag = $r.Lista
    $r.Buscar.Add_TextChanged({ $l = $this.Tag; $l.Tag.Busca = $this.Text.Trim(); $l.Tag.Scroll = 0; Lista-Recalcular $l })
    $sub.Controls.Add((Reg $r.Buscar 'full'))
    $sub.Controls.Add((New-Texto 'Mostrar:' 0 ($y0 + 98) 64 30 $fDesc $cTexto2))
    $r.Filtro = New-Segmentos $sub 66 ($y0 + 94) $filtros { param($v, $l) Lista-Filtrar $l $v } 34 $r.Lista
    Segmentos-Marcar $r.Filtro ''
    $r.Si = New-Boton $txtSi 200 44
    $sub.Controls.Add((Reg $r.Si 'h0' 46))
    $r.No = New-Boton $txtNo 200 44
    $sub.Controls.Add((Reg $r.No 'h1' 46))
    return $r
}

# ==========================================================
#   ESTADO SIEMPRE VISIBLE (arriba)
# ==========================================================
$tarjetas = @{}
foreach ($nt in @('Memoria libre', 'Espacio libre', 'Batería', 'Animaciones')) {
    $tp = New-Object System.Windows.Forms.Panel
    $tp.Size = New-Object System.Drawing.Size(170, 76)
    $tp.Margin = New-Object System.Windows.Forms.Padding(0, 0, 10, 0)
    $tp.BackColor = $cPanel
    Doble-Buffer $tp
    $tp.Add_Paint({
        param($s, $e)
        Pintar-Tarjeta $s $e.Graphics
        $g = $e.Graphics
        $r = Ruta-Redonda 14 0 36 3 1.5
        $g.FillPath((Pincel $cAcento), $r); $r.Dispose()
    })
    $icoT = @{ 'Memoria libre' = 0xE964; 'Espacio libre' = 0xEDA2; 'Batería' = 0xEBA7; 'Animaciones' = 0xE945 }
    if ($fIconos) {
        $li = New-Texto ([string][char]$icoT[$nt]) 140 8 24 24 $fIconos $cAcentoSuave
        $tp.Controls.Add($li)
    }
    $tp.Controls.Add((New-Texto $nt 14 10 130 20 $fDesc $cTexto2))
    $v = New-Texto "-" 14 30 154 40 $fGrande $cTexto
    $tp.Controls.Add($v)
    $tarjetas[$nt] = $v
    $estadoBar.Controls.Add($tp)
}
$infoCel = New-Object System.Windows.Forms.Panel
$infoCel.Size = New-Object System.Drawing.Size(260, 76)
$infoCel.BackColor = $cFondo
$lblModelo = New-Texto '' 6 4 250 22 $fNegrita $cTexto
$infoCel.Controls.Add($lblModelo)
$lblActualizado = New-Texto 'Se actualiza solo' 6 26 250 20 $fChica $cTexto2
$infoCel.Controls.Add($lblActualizado)
$btnActualizar = New-Boton 'Actualizar' 110 26
$btnActualizar.Location = New-Object System.Drawing.Point(6, 48)
$btnActualizar.Font = $fChica
$infoCel.Controls.Add($btnActualizar)
$estadoBar.Controls.Add($infoCel)

# ==========================================================
#   SECCIÓN: Inicio (Optimizar / Historial)
# ==========================================================

# ==========================================================
#   Pantalla de Inicio (tablero con el estado del celular)
# ==========================================================
function New-Donut([string]$tit, $col) {
    $p = New-Object System.Windows.Forms.Panel
    $p.BackColor = $cPanel
    $p.Tag = @{ Pct = 0; Col = $col; Tit = $tit; Val = '-'; Sub = '' }
    Doble-Buffer $p
    $p.Add_Paint({
        param($s, $e)
        try {
            $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
            Pintar-Tarjeta $s $g
            $t = $s.Tag
            $bx = 16; $by = [int](($s.Height - 72) / 2); $d = 72; $gr = 7
            $penBg = New-Object System.Drawing.Pen($cPanel2, $gr)
            $g.DrawEllipse($penBg, ($bx + $gr / 2), ($by + $gr / 2), ($d - $gr), ($d - $gr)); $penBg.Dispose()
            $pct = [Math]::Max(0, [Math]::Min(100, [int]$t.Pct))
            if ($pct -gt 0) {
                $penFg = New-Object System.Drawing.Pen($t.Col, $gr)
                $penFg.StartCap = 'Round'; $penFg.EndCap = 'Round'
                $g.DrawArc($penFg, ($bx + $gr / 2), ($by + $gr / 2), ($d - $gr), ($d - $gr), -90, (360.0 * $pct / 100.0)); $penFg.Dispose()
            }
            $fl = [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, NoPrefix'
            [System.Windows.Forms.TextRenderer]::DrawText($g, ([string]$pct + '%'), $fNegrita, (New-Object System.Drawing.Rectangle($bx, $by, $d, $d)), $cTexto, $fl)
            $tx = $bx + $d + 14
            [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$t.Tit, $fChica, (New-Object System.Drawing.Point($tx, ($by + 6))), (Aclarar $cTexto2 -20), [System.Windows.Forms.TextFormatFlags]'NoPrefix')
            [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$t.Val, $fNegrita, (New-Object System.Drawing.Rectangle($tx, ($by + 24), ($s.Width - $tx - 10), 22)), $cTexto, [System.Windows.Forms.TextFormatFlags]'NoPrefix, EndEllipsis')
            [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$t.Sub, $fChica, (New-Object System.Drawing.Point($tx, ($by + 46))), $cTexto2, [System.Windows.Forms.TextFormatFlags]'NoPrefix')
        } catch {}
    })
    return $p
}
function New-StatCard([string]$tit, $col) {
    $p = New-Object System.Windows.Forms.Panel
    $p.BackColor = $cPanel
    Doble-Buffer $p
    $p.Tag = $col
    $p.Add_Paint({
        param($s, $e)
        $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
        Pintar-Tarjeta $s $g
        $r = Ruta-Redonda 16 0 36 3 1.5; $g.FillPath((Pincel $s.Tag), $r); $r.Dispose()
    })
    $lblT = New-Texto $tit 18 16 220 16 $fChica (Aclarar $cTexto2 -20)
    $p.Controls.Add($lblT)
    $lblV = New-Texto '-' 18 36 220 40 $fGrande $cTexto
    $p.Controls.Add($lblV)
    return @{ P = $p; V = $lblV }
}

$secInicio = New-Object System.Windows.Forms.Panel
$secInicio.Dock = 'Fill'
$secInicio.BackColor = $cFondo
$secInicio.Visible = $false
Doble-Buffer $secInicio
$secInicio.Add_Paint({
    param($s, $e)
    $r = New-Object System.Drawing.RectangleF(0, 0, 10, [Math]::Max(1, $s.Height))
    $grad = New-Object System.Drawing.Drawing2D.LinearGradientBrush($r, (Aclarar $cFondo 5), (Aclarar $cFondo -4), [single]90)
    $e.Graphics.FillRectangle($grad, 0, 0, $s.Width, $s.Height); $grad.Dispose()
})
$secInicio.Visible = $true
$script:secDash = $secInicio

$lblSaludo = New-Texto 'Hola' 28 16 600 38 $fTitulo $cTexto
$secInicio.Controls.Add($lblSaludo)
$lblSaludoSub = New-Texto '' 28 56 700 22 $fDesc $cTexto2
$secInicio.Controls.Add($lblSaludoSub)

$script:donBat = New-Donut 'BATERÍA' $cVerde
$secInicio.Controls.Add($script:donBat)
$sm = New-StatCard 'MEMORIA LIBRE' $cViol; $script:statMem = $sm.V; $cardMem = $sm.P; $secInicio.Controls.Add($cardMem)
$se = New-StatCard 'ESPACIO LIBRE' $cAmarillo; $script:statEsp = $se.V; $cardEsp = $se.P; $secInicio.Controls.Add($cardEsp)

$cardEquipo = New-Object System.Windows.Forms.Panel
$cardEquipo.BackColor = $cPanel
Doble-Buffer $cardEquipo
$cardEquipo.Add_Paint({ param($s, $e) Pintar-Tarjeta $s $e.Graphics })
$secInicio.Controls.Add($cardEquipo)
$cardEquipo.Controls.Add((New-Texto 'Tu celular' 18 14 300 24 $fSub $cTexto))
$script:specVal = @{}
$yy = 46
foreach ($kk in @('Modelo', 'Android', 'Batería', 'Temperatura')) {
    $sep = New-Object System.Windows.Forms.Panel
    $sep.SetBounds(18, $yy, 100, 1); $sep.BackColor = (Aclarar $cPanel 14); $sep.Anchor = 'Top, Left, Right'
    $cardEquipo.Controls.Add($sep)
    $lk = New-Texto $kk 18 ($yy + 8) 160 20 $fDesc $cTexto2
    $cardEquipo.Controls.Add($lk)
    $lv = New-Texto '-' 150 ($yy + 8) 150 20 $fDesc $cTexto
    $lv.TextAlign = 'MiddleRight'; $lv.Anchor = 'Top, Right'
    $cardEquipo.Controls.Add($lv)
    $script:specVal[$kk] = $lv
    $yy += 34
}

function Saludo-Hora {
    $h = (Get-Date).Hour
    if ($h -lt 6) { return 'Buenas noches' }
    if ($h -lt 13) { return 'Buenos días' }
    if ($h -lt 20) { return 'Buenas tardes' }
    return 'Buenas noches'
}
function Lay-Inicio {
    $W = $secInicio.ClientSize.Width
    $H = $secInicio.ClientSize.Height
    if ($W -lt 60) { return }
    $pad = 28; $gap = 14
    $lblSaludo.Width = $W - 2 * $pad
    $lblSaludoSub.Width = $W - 2 * $pad
    $y0 = 92
    $dw = [int](($W - 2 * $pad - 2 * $gap) / 3)
    $script:donBat.SetBounds($pad, $y0, $dw, 104)
    $cardMem.SetBounds(($pad + $dw + $gap), $y0, $dw, 104)
    $cardEsp.SetBounds(($pad + 2 * ($dw + $gap)), $y0, ($W - 2 * $pad - 2 * ($dw + $gap)), 104)
    $y1 = $y0 + 104 + $gap
    $ch = [Math]::Max(170, $H - $y1 - 16)
    $cardEquipo.SetBounds($pad, $y1, ($W - 2 * $pad), $ch)
}
$secInicio.Add_Resize({ Lay-Inicio })

function Llenar-Inicio($d) {
    if (-not $script:donBat) { return }
    $lblSaludo.Text = Saludo-Hora
    $conectado = ([string]$d.MOD -and [string]$d.BAT -match '^\d+$')
    if ($conectado) { $lblSaludoSub.Text = [string]$d.MOD + '   -   Android ' + [string]$d.AND }
    else { $lblSaludoSub.Text = 'Conectá el celular por USB para ver su estado.' }
    $bat = 0; if ([string]$d.BAT -match '^\d+$') { $bat = [int]$d.BAT }
    $script:donBat.Tag.Pct = $bat
    $script:donBat.Tag.Val = 'Batería'
    if ($d.TEMPC) { $script:donBat.Tag.Sub = [string]$d.TEMPC + '°C' } else { $script:donBat.Tag.Sub = '' }
    if (-not $conectado) { $script:donBat.Tag.Col = $cTexto2 }
    elseif ($bat -gt 40) { $script:donBat.Tag.Col = $cVerde }
    elseif ($bat -gt 15) { $script:donBat.Tag.Col = $cAmarillo }
    else { $script:donBat.Tag.Col = $cRojo }
    $script:donBat.Invalidate()
    if ($d.MEMT) { $script:statMem.Text = [string]$d.MEMT }
    if ($d.ESP) { $script:statEsp.Text = [string]$d.ESP }
    if ($conectado) {
        $script:specVal['Modelo'].Text = [string]$d.MOD
        $script:specVal['Android'].Text = 'Android ' + [string]$d.AND
        $script:specVal['Batería'].Text = [string]$d.BAT + '%'
        if ($d.TEMPC) { $script:specVal['Temperatura'].Text = [string]$d.TEMPC + '°C' } else { $script:specVal['Temperatura'].Text = '-' }
    } else {
        foreach ($kk in @('Modelo', 'Android', 'Batería', 'Temperatura')) { $script:specVal[$kk].Text = '-' }
    }
}


$sInicio = Nueva-Seccion 'Resumen' 'Resumen' 'Optimizá el celular con un solo botón y mirá todo lo que mejoró.'
$pestInicio = New-Pestanas $sInicio 70 @('Estado', 'Optimizar', 'Cambios activos', 'Historial')
$secInicio.Dock = 'Fill'
$pestInicio.Paneles['Estado'].Controls.Add($secInicio)
$pestInicio.AlCambiar = { param($n) Ajustar-Derecha; if ($n -eq 'Historial') { Llenar-Historial }; if ($n -eq 'Estado') { Lay-Inicio; Llenar-Estado } }
$sub = $pestInicio.Paneles['Optimizar']
$btnCompleta = New-Boton 'OPTIMIZAR TODO' 400 58 $true
$btnCompleta.Font = $fSub
$btnCompleta.Location = New-Object System.Drawing.Point(0, 0)
$sub.Controls.Add((Reg $btnCompleta 'full'))
Agregar-Nota $sub 64 'Acelera, libera espacio, cierra apps, optimiza las apps y ordena el almacenamiento. Tarda entre 5 y 20 minutos.'
$btnReiniciar = New-Boton 'Reiniciar celular' 200 44
$btnReiniciar.Location = New-Object System.Drawing.Point(0, 112)
$sub.Controls.Add((Reg $btnReiniciar 'h0'))
$btnVolver = New-Boton 'Volver todo como estaba' 200 44
$btnVolver.Location = New-Object System.Drawing.Point(0, 112)
$sub.Controls.Add((Reg $btnVolver 'h1'))
$sub.Controls.Add((New-Texto 'Optimizar solo cada semana:' 0 174 200 30 $fNegrita $cTexto))
$segAuto = New-Segmentos $sub 204 170 @(@{ Texto = 'Sí'; Valor = 'si' }, @{ Texto = 'No'; Valor = 'no' }) {
    param($v)
    $script:Datos.Auto = ($v -eq 'si')
    Guardar-Datos
} 34
Agregar-Nota $sub 208 'Cuando conectás el celular, si pasó más de una semana desde la última vez, se optimiza solo.' 22
$ayuda = New-Object System.Windows.Forms.Panel
$ayuda.Location = New-Object System.Drawing.Point(0, 242)
$ayuda.Size = New-Object System.Drawing.Size(400, 150)
$ayuda.BackColor = $cPanel
$sub.Controls.Add((Reg $ayuda 'full'))
$ayuda.Controls.Add((New-Texto '¿Primera vez? Así se usa:' 18 12 360 24 $fSub $cAcentoSuave))
$pasos = New-Texto ("1.  Conectá el celular a la PC con el cable.`n2.  Si el celular pregunta, tocá ""Permitir"".`n3.  Tocá OPTIMIZAR TODO y esperá a que llegue al 100%.`n4.  Cuando termine, tocá ""Reiniciar celular"".") 18 40 360 104 $fNormal $cTexto
$ayuda.Controls.Add((Reg $pasos 'full'))

$sub = $pestInicio.Paneles['Cambios activos']
Agregar-Nota $sub 0 'Todo lo que cambiaste con el programa y sigue activo. Marcá lo que quieras deshacer, o tocalo en su sección para apagarlo.' 42
$listaCambios = New-ListaLinda $true 44 $fNormal 'No hay cambios activos: el celular está como vino. (Si no está conectado, conectalo para ver.)'
$listaCambios.Location = New-Object System.Drawing.Point(0, 48)
$sub.Controls.Add((Reg $listaCambios 'full' 0 56))
$btnDeshacer = New-Boton 'Deshacer las marcadas' 200 44 $true
$sub.Controls.Add((Reg $btnDeshacer 'h0' 46))
$btnVolver2 = New-Boton 'Volver todo como estaba' 200 44
$sub.Controls.Add((Reg $btnVolver2 'h1' 46))

$sub = $pestInicio.Paneles['Historial']
$lblTotales = New-Texto 'Todavía no hay nada guardado.' 0 0 400 52 $fSub $cTexto
$sub.Controls.Add((Reg $lblTotales 'full'))
$listaHist = New-ListaLinda $false 40 $fNormal 'Cada vez que optimices, borres temporales, cierres apps o muevas fotos a la PC, va a quedar anotado acá cuánto liberaste.'
$listaHist.Location = New-Object System.Drawing.Point(0, 58)
$sub.Controls.Add((Reg $listaHist 'full' 0 0))

# ==========================================================
#   SECCIÓN: Velocidad (Rendimiento / Pantalla / Juegos)
# ==========================================================
$sVel = Nueva-Seccion 'Velocidad' 'Velocidad' 'Que todo abra y responda más rápido, y más rendimiento para jugar.'
$pestVel = New-Pestanas $sVel 70 @('Rendimiento', 'Qué está abierto', 'Pantalla', 'Juegos')
$sub = $pestVel.Paneles['Rendimiento']
Agregar-Subtitulo $sub 0 'Velocidad de las animaciones'
$segAnim = New-Segmentos $sub 0 32 @(@{ Texto = 'Sin animaciones'; Valor = '0' }, @{ Texto = 'Rápidas'; Valor = '0.5' }, @{ Texto = 'Normales'; Valor = '1' }) {
    param($v)
    switch ($v) { '0' { $null = Iniciar-Tarea $tAnim0 } '0.5' { $null = Iniciar-Tarea $tAnim5 } '1' { $null = Iniciar-Tarea $tAnim1 } }
} 38
Agregar-Nota $sub 76 'La violeta es la que tenés ahora. "Rápidas" es la más recomendada.' 22
$null = Agregar-Fila $sub 110 'Cerrar apps abiertas' 'Libera memoria. No cierra WhatsApp, Telegram ni alarmas.' $tCerrar
$null = Agregar-Fila $sub 168 'Optimizar apps' 'Las apps abren más rápido. Tarda unos minutos.' $tOptApps
$null = Agregar-Fila $sub 226 'Optimización profunda' 'Lo máximo en velocidad de apps. Tarda de 10 a 40 minutos.' $tProfunda
$btnMemExtra = Agregar-Fila $sub 284 'Memoria extra' 'Revisa si el celular usa parte del almacenamiento como memoria (es más lenta) y te ayuda a apagarla.'
$btnLimite = Agregar-Fila $sub 342 'Límite de apps abiertas' 'Que el celular deje pocas apps abiertas atrás. Te explica cómo y abre el lugar en el celular.'

$aTareas = Armar-PestanaApps $pestVel.Paneles['Qué está abierto'] 'Lo que más memoria usa aparece arriba. Marcá lo que no estés usando y cerralo. Lo de "Sistema" es Android funcionando y no se puede cerrar.' @(@{ Texto = 'Todo'; Valor = '' }, @{ Texto = 'Apps'; Valor = 'app' }, @{ Texto = 'Sistema'; Valor = 'sis' }) 'Cerrar marcadas' 'Cerrar todas las apps' 'Tocá "Actualizar lista" para ver qué está abierto.'
$lblMemUso = New-Texto '' 316 48 300 36 $fNegrita $cTexto
$lblMemUso.TextAlign = 'MiddleLeft'
$pestVel.Paneles['Qué está abierto'].Controls.Add((Reg $lblMemUso 'full'))

$sub = $pestVel.Paneles['Pantalla']
Agregar-Interruptor $sub 0 'pantalla' 'Pantalla al máximo' 'Usa la frecuencia más alta (90 o 120 Hz). Se ve más suave.' { $null = Iniciar-Tarea $tPantalla } { $null = Iniciar-Tarea $tDeshacer @('pantalla') }
Agregar-Interruptor $sub 66 'blur' 'Quitar desenfoque' 'Saca el efecto borroso de los menús. Menos carga.' { $null = Iniciar-Tarea $tBlur } { $null = Iniciar-Tarea $tDeshacer @('blur') }
Agregar-Interruptor $sub 132 'noche' 'Modo oscuro' 'Descansa la vista y ahorra batería en pantallas AMOLED.' { $null = Iniciar-Tarea $tOscuro } { $null = Iniciar-Tarea $tDeshacer @('noche') }
Agregar-Interruptor $sub 198 'oscurotodo' 'Modo oscuro forzado en todas las apps' 'También las apps que no tienen modo oscuro. Se apaga al reiniciar.' { $null = Iniciar-Tarea $tOscuroTodo } { $null = Iniciar-Tarea $tDeshacer @('oscurotodo') }
Agregar-Nota $sub 202 'Tocá el interruptor para prender o apagar. Todo lo activo también aparece en Resumen > "Cambios activos".' 40

$sub = $pestVel.Paneles['Juegos']
Agregar-Interruptor $sub 0 'juego' 'Modo juego' 'El procesador trabaja parejo, sin bajones. Se apaga solo al reiniciar.' { $null = Iniciar-Tarea $tJuego } { $null = Iniciar-Tarea $tDeshacer @('juego') }
$aJuegos = Armar-PestanaApps $sub 'El celular recuerda el modo de cada juego y lo usa solo al abrirlo, aunque no esté conectado. Rendimiento = más FPS y más batería.' @(@{ Texto = 'Todos'; Valor = '' }, @{ Texto = 'Rendimiento'; Valor = 'perf' }, @{ Texto = 'Normal'; Valor = 'normal' }) 'Modo rendimiento' 'Modo normal' 'Tocá "Actualizar lista" para buscar tus juegos.' 66

# ==========================================================
#   SECCIÓN: Batería (General / Apps que lo despiertan)
# ==========================================================
$sBat = Nueva-Seccion 'Batería' 'Batería' 'Revisá tu batería y hacé que dure más.'
$pestBat = New-Pestanas $sBat 70 @('General', 'Apps que lo despiertan')
$sub = $pestBat.Paneles['General']
$null = Agregar-Fila $sub 0 'Salud de la batería' 'Cuánto carga comparado con cuando era nueva y si conviene cambiarla.' $tSaludBat
$null = Agregar-Fila $sub 58 'Qué gasta batería' 'Las apps que más batería usaron desde la última vez que lo cargaste.' $tBateria
Agregar-Interruptor $sub 116 'busquedas' 'Apagar búsquedas de fondo' 'El WiFi y el Bluetooth dejan de buscar redes solos.' { $null = Iniciar-Tarea $tBusquedas } { $null = Iniciar-Tarea $tDeshacer @('busquedas') }
$btnProteger = Agregar-Fila $sub 182 'Proteger la batería' 'Que deje de cargar antes del 100% para que la batería dure más años.'
Agregar-Nota $sub 246 'Para elegir qué apps pueden funcionar cuando no las usás, andá a Apps > Segundo plano.' 22
Agregar-Subtitulo $sub 282 'Apagar la pantalla después de'
$script:ToutActual = 0; $script:ToutOriginal = 0
$segTiempo = New-Segmentos $sub 0 314 @(@{ Texto = '15 s'; Valor = '15000' }, @{ Texto = '30 s'; Valor = '30000' }, @{ Texto = '1 min'; Valor = '60000' }, @{ Texto = '2 min'; Valor = '120000' }, @{ Texto = '5 min'; Valor = '300000' }, @{ Texto = '10 min'; Valor = '600000' }) {
    param($v)
    $script:ToutActual = [int]$v
    Actualizar-Estimado
    $null = Iniciar-Tarea $tTiempoPantalla $v
} 36
$lblEstimado = New-Texto 'Conectá el celular para ver cuánto podés ahorrar.' 0 358 600 60 $fDesc $cTexto2
$sub.Controls.Add((Reg $lblEstimado 'full'))
function Texto-Tiempo([int]$ms) { if ($ms -lt 60000) { return ([string][int]($ms / 1000) + ' s') } return ([string][Math]::Round($ms / 60000, 1) + ' min') }
function Actualizar-Estimado {
    $base = $script:ToutOriginal; $nuevo = $script:ToutActual
    if ($base -le 0 -or $nuevo -le 0) { return }
    if ($nuevo -ge $base) {
        $lblEstimado.Text = 'Antes lo tenías en ' + (Texto-Tiempo $base) + '. Con ' + (Texto-Tiempo $nuevo) + ' no hay ahorro (la pantalla queda prendida igual o más tiempo).'
        return
    }
    # Estimado: el celular queda sin tocar unas 40 veces por día y la pantalla gasta cerca de 0,4 W (batería de unos 19 Wh)
    $minDia = [Math]::Round((($base - $nuevo) / 1000.0) * 40 / 60)
    $pct = [Math]::Round($minDia * 0.4 / 60 / 19 * 100, 1)
    $lblEstimado.Text = 'Antes: ' + (Texto-Tiempo $base) + '  ->  Ahora: ' + (Texto-Tiempo $nuevo) + "`n" + 'Ahorro estimado: unos ' + $minDia + ' minutos menos de pantalla prendida por día (cerca de ' + $pct + '% de batería), si dejás el celular sin tocar unas 40 veces al día.'
}

$aWake = Armar-PestanaApps $pestBat.Paneles['Apps que lo despiertan'] 'Algunas apps "despiertan" el celular a cada rato aunque esté bloqueado. Arriba aparecen las que lo hicieron hace menos tiempo. No bloquees mensajes, alarmas ni música.' @(@{ Texto = 'Todas'; Valor = '' }, @{ Texto = 'Permitidas'; Valor = 'perm' }, @{ Texto = 'Bloqueadas'; Valor = 'bloq' }) 'Bloquear marcadas' 'Permitir marcadas' 'Tocá "Actualizar lista" para ver tus apps.'

# ==========================================================
#   SECCIÓN: Apps (con pestañas)
# ==========================================================
$sApps = Nueva-Seccion 'Apps' 'Apps' 'Todo lo de tus apps en un solo lugar.'
$pestApps = New-Pestanas $sApps 70 @('Mis apps', 'Pausa', 'Segundo plano', 'De fábrica', 'Actualizaciones')

$aMis = Armar-PestanaApps $pestApps.Paneles['Mis apps'] 'Arriba aparecen las que hace más tiempo que no usás. Para instalar una app, arrastrá el archivo .apk a la lista.' @(@{ Texto = 'Todas'; Valor = '' }, @{ Texto = 'Sin usar hace +30 días'; Valor = 'vieja' }, @{ Texto = 'Usadas'; Valor = 'usada' }) 'Desinstalar marcadas' 'Instalar app (.apk)' 'Tocá "Actualizar lista" para ver tus apps.'
$aPausa = Armar-PestanaApps $pestApps.Paneles['Pausa'] 'Activada: si no la usás por meses, el celular la "duerme" y ahorra espacio. Desactivada: nunca se duerme (ideal para bancos, alarmas y trabajo).' @(@{ Texto = 'Todas'; Valor = '' }, @{ Texto = 'Activadas'; Valor = 'si' }, @{ Texto = 'Desactivadas'; Valor = 'no' }) 'Activar pausa' 'Desactivar pausa' 'Tocá "Actualizar lista" para ver tus apps.'
$aFondo = Armar-PestanaApps $pestApps.Paneles['Segundo plano'] 'Las restringidas no funcionan cuando no las estás usando, ni arrancan solas al prender el celular: ahorran memoria y batería. Las de mensajes conviene dejarlas libres.' @(@{ Texto = 'Todas'; Valor = '' }, @{ Texto = 'Libres'; Valor = 'libre' }, @{ Texto = 'Restringidas'; Valor = 'restr' }, @{ Texto = 'Arrancan solas'; Valor = 'boot' }) 'Restringir marcadas' 'Dejar libres marcadas' 'Tocá "Actualizar lista" para ver tus apps.'
$aFab = Armar-PestanaApps $pestApps.Paneles['De fábrica'] 'Apps que vienen de fábrica y se pueden apagar sin problema. Liberan memoria y batería, y las podés volver a activar cuando quieras.' @(@{ Texto = 'Todas'; Valor = '' }, @{ Texto = 'Activas'; Valor = 'act' }, @{ Texto = 'Apagadas'; Valor = 'apag' }) 'Apagar marcadas' 'Volver a activar marcadas' 'Tocá "Actualizar lista" para buscar apps de fábrica.'
$aAct = Armar-PestanaApps $pestApps.Paneles['Actualizaciones'] 'Las apps que hace mucho que no se actualizan suelen andar más lento o con errores. Arriba están las más viejas.' @(@{ Texto = 'Todas'; Valor = '' }, @{ Texto = 'Sin actualizar +6 meses'; Valor = 'vieja' }, @{ Texto = 'Al día'; Valor = 'ok' }) 'Ver la marcada en Play Store' 'Actualizar todas en Play Store' 'Tocá "Actualizar lista" para revisar tus apps.'
$aMis.Lista.AllowDrop = $true

# ==========================================================
#   SECCIÓN: Espacio y archivos (con pestañas)
# ==========================================================
$sEsp = Nueva-Seccion 'Espacio' 'Espacio y archivos' 'Liberá lugar y pasá archivos entre el celular y la PC.'
$pestEsp = New-Pestanas $sEsp 70 @('Liberar espacio', 'Del celular a la PC', 'De la PC al celular')

$sub = $pestEsp.Paneles['Liberar espacio']
$null = Agregar-Fila $sub 0 'Mantenimiento' 'Ordena la memoria interna para leer y guardar más rápido.' $tMantenimiento
$aCache = Armar-PestanaApps $sub 'Archivos temporales de cada app (las que más juntaron, arriba). Borrarlos no toca tus sesiones, chats ni fotos. Los tamaños son aproximados.' @(@{ Texto = 'Todas'; Valor = '' }, @{ Texto = 'Más de 100 MB'; Valor = 'grande' }) 'Limpiar las marcadas' 'Limpiar todas las apps' 'Tocá "Actualizar lista" para ver los temporales de cada app.' 58

$sub = $pestEsp.Paneles['Del celular a la PC']
Agregar-Nota $sub 0 'Primero se copian a la PC y se revisa que cada archivo llegó completo. Recién ahí se borran del celular. Si alguno falla, queda en el celular.' 42
$listaCats = New-ListaLinda $true 34 $fNormal ''
$listaCats.Location = New-Object System.Drawing.Point(0, 48)
$listaCats.Height = 34 * $Categorias.Count + 2
$sub.Controls.Add((Reg $listaCats 'full'))
$itemsCat = @()
foreach ($c in $Categorias) { $itemsCat += , @{ T = $c.Nombre; M = [bool]$c.Marcada; D = $c } }
Lista-Poner $listaCats $itemsCat
$yC = 48 + $listaCats.Height + 10
$script:Destino = [System.IO.Path]::Combine([Environment]::GetFolderPath('MyPictures'), 'Celular')
$sub.Controls.Add((New-Texto 'Se guardan en:' 0 $yC 110 22 $fNegrita $cTexto2))
$lblDestino = New-Texto $script:Destino 112 $yC 300 22 $fDesc $cTexto
$lblDestino.AutoEllipsis = $true
$sub.Controls.Add((Reg $lblDestino 'full'))
$btnCarpeta = New-Boton 'Cambiar carpeta' 150 34
$btnCarpeta.Location = New-Object System.Drawing.Point(0, ($yC + 28))
$sub.Controls.Add($btnCarpeta)
$btnMover = New-Boton 'Mover a la PC' 300 46 $true
$btnMover.Location = New-Object System.Drawing.Point(0, ($yC + 72))
$sub.Controls.Add($btnMover)
Agregar-Nota $sub ($yC + 124) 'Las fotos de WhatsApp que muevas ya no se verán dentro de los chats (quedan en la PC).' 22

$sub = $pestEsp.Paneles['De la PC al celular']
Agregar-Nota $sub 0 'Arrastrá fotos, música, documentos o carpetas al recuadro. Se copian al celular (en la PC no se borra nada).' 42
$sub.Controls.Add((New-Texto 'Guardar en:' 0 52 86 30 $fDesc $cTexto2))
$segDest = New-Segmentos $sub 88 48 @(@{ Texto = 'Descargas'; Valor = '/sdcard/Download' }, @{ Texto = 'Fotos'; Valor = '/sdcard/Pictures' }, @{ Texto = 'Música'; Valor = '/sdcard/Music' }, @{ Texto = 'Documentos'; Valor = '/sdcard/Documents' }) $null 34
Segmentos-Marcar $segDest '/sdcard/Download'
$zona = New-ZonaSoltar "Arrastrá acá los archivos o carpetas`n`no tocá para elegirlos"
$zona.Location = New-Object System.Drawing.Point(0, 96)
$sub.Controls.Add((Reg $zona 'full' 0 56))
$btnElegirArch = New-Boton 'Elegir archivos' 200 44
$sub.Controls.Add((Reg $btnElegirArch 'h0' 46))
$btnElegirCarp = New-Boton 'Elegir carpeta' 200 44
$sub.Controls.Add((Reg $btnElegirCarp 'h1' 46))

# ==========================================================
#   SECCIÓN: Productividad (Concentración / Recordatorios / Escribir y links / Notificaciones)
# ==========================================================
$sProd = Nueva-Seccion 'Productividad' 'Productividad' 'Concentrate, organizate y usá el celular desde la PC.'
$pestProd = New-Pestanas $sProd 70 @('Concentración', 'Recordatorios', 'Escribir y links', 'Notificaciones')

$sub = $pestProd.Paneles['Concentración']
$sub.Controls.Add((New-Texto 'Durante:' 0 4 70 30 $fNegrita $cTexto))
$segDuracion = New-Segmentos $sub 72 0 @(@{ Texto = '25 min'; Valor = '25' }, @{ Texto = '1 hora'; Valor = '60' }, @{ Texto = '2 horas'; Valor = '120' }, @{ Texto = 'Hasta que la termine'; Valor = '0' }) $null 34
Segmentos-Marcar $segDuracion '60'
$aConc = Armar-PestanaApps $sub 'Las apps marcadas se bloquean (no se pueden abrir) y se activa "No molestar". Termina sola a la hora elegida, aunque desconectes el celular.' @(@{ Texto = 'Todas'; Valor = '' }, @{ Texto = 'Redes y videos'; Valor = 'social' }) 'Empezar concentración' 'Terminar ahora' 'Cargando tus apps...' 42
Estilo-Boton $aConc.Si $true
$lblConc = New-Texto '' 316 90 300 36 $fNegrita $cVerde
$lblConc.TextAlign = 'MiddleLeft'
$sub.Controls.Add((Reg $lblConc 'full'))

$sub = $pestProd.Paneles['Recordatorios']
Agregar-Nota $sub 0 'Se guarda como alarma en el celular con tu mensaje: suena a la hora que elijas, aunque lo desconectes de la PC.' 42
$sub.Controls.Add((New-Texto '¿Qué te recuerdo?' 0 50 200 24 $fNegrita $cTexto))
$txtRecordar = New-Object System.Windows.Forms.TextBox
$txtRecordar.BackColor = $cPanel
$txtRecordar.ForeColor = $cTexto
$txtRecordar.BorderStyle = 'FixedSingle'
$txtRecordar.Font = New-Object System.Drawing.Font('Segoe UI', 12)
$txtRecordar.Location = New-Object System.Drawing.Point(0, 78)
$sub.Controls.Add((Reg $txtRecordar 'full'))
$sub.Controls.Add((New-Texto '¿Cuándo?' 0 126 200 24 $fNegrita $cTexto))
$segCuando = New-Segmentos $sub 0 154 @(@{ Texto = 'En 15 min'; Valor = '15' }, @{ Texto = 'En 30 min'; Valor = '30' }, @{ Texto = 'En 1 hora'; Valor = '60' }, @{ Texto = 'En 3 horas'; Valor = '180' }) {
    param($v)
    $f = (Get-Date).AddMinutes([int]$v)
    $script:RecH = $f.Hour; $script:RecM = $f.Minute
    Mostrar-HoraRec
} 36
$sub.Controls.Add((New-Texto 'o elegí la hora:' 0 206 120 40 $fDesc $cTexto2))
$script:RecH = (Get-Date).AddHours(1).Hour
$script:RecM = 0
$btnHMenos = New-Boton '-' 40 40; $btnHMenos.Location = New-Object System.Drawing.Point(124, 204); $btnHMenos.Font = $fSub; $sub.Controls.Add($btnHMenos)
$lblHora = New-Texto '' 168 204 110 40 $fGrande $cTexto
$lblHora.TextAlign = 'MiddleCenter'
$lblHora.BackColor = $cPanel
$sub.Controls.Add($lblHora)
$btnHMas = New-Boton '+' 40 40; $btnHMas.Location = New-Object System.Drawing.Point(282, 204); $btnHMas.Font = $fSub; $sub.Controls.Add($btnHMas)
$sub.Controls.Add((New-Texto 'hora' 124 246 200 20 $fChica $cTexto2))
$btnMMenos = New-Boton '-' 40 40; $btnMMenos.Location = New-Object System.Drawing.Point(336, 204); $btnMMenos.Font = $fSub; $sub.Controls.Add($btnMMenos)
$btnMMas = New-Boton '+' 40 40; $btnMMas.Location = New-Object System.Drawing.Point(380, 204); $btnMMas.Font = $fSub; $sub.Controls.Add($btnMMas)
$sub.Controls.Add((New-Texto 'minutos (de a 5)' 336 246 200 20 $fChica $cTexto2))
$btnRecordar = New-Boton 'Crear recordatorio' 200 44 $true
$btnRecordar.Location = New-Object System.Drawing.Point(0, 280)
$sub.Controls.Add((Reg $btnRecordar 'h0'))
$btnVerAlarmas = New-Boton 'Ver alarmas en el celular' 200 44
$btnVerAlarmas.Location = New-Object System.Drawing.Point(0, 280)
$sub.Controls.Add((Reg $btnVerAlarmas 'h1'))

$sub = $pestProd.Paneles['Escribir y links']
Agregar-Nota $sub 0 'Escribí acá con el teclado de la PC. Antes, en el celular, tocá donde querés que aparezca el texto (un chat, un buscador, etc.).' 42
$txtEnviar = New-Object System.Windows.Forms.TextBox
$txtEnviar.Multiline = $true
$txtEnviar.ScrollBars = 'None'
$txtEnviar.WordWrap = $true
$txtEnviar.AcceptsReturn = $true
$txtEnviar.BackColor = $cPanel
$txtEnviar.ForeColor = $cTexto
$txtEnviar.BorderStyle = 'FixedSingle'
$txtEnviar.Font = New-Object System.Drawing.Font('Segoe UI', 11)
$txtEnviar.Location = New-Object System.Drawing.Point(0, 48)
$txtEnviar.Height = 130
$sub.Controls.Add((Reg $txtEnviar 'full'))
$sub.Controls.Add((New-Texto 'Al terminar:' 0 192 90 30 $fDesc $cTexto2))
$segEnter = New-Segmentos $sub 92 188 @(@{ Texto = 'No apretar Enter'; Valor = 'no' }, @{ Texto = 'Apretar Enter (enviar)'; Valor = 'si' }) $null 34
Segmentos-Marcar $segEnter 'no'
$btnEscribir = New-Boton 'Escribir en el celular' 200 44 $true
$btnEscribir.Location = New-Object System.Drawing.Point(0, 236)
$sub.Controls.Add((Reg $btnEscribir 'h0'))
$btnLink = New-Boton 'Abrir como link en el celular' 200 44
$btnLink.Location = New-Object System.Drawing.Point(0, 236)
$sub.Controls.Add((Reg $btnLink 'h1'))
Agregar-Nota $sub 290 'Las tildes y la ñ se mandan sin acento: Android no deja escribirlas desde la PC. Para copiar y pegar con todo, usá "Ver el celular en la PC" (ahí Ctrl+C y Ctrl+V funcionan entre los dos).' 62

$sub = $pestProd.Paneles['Notificaciones']
$sub.Controls.Add((New-Texto 'Ver las del celular en la PC:' 0 4 210 30 $fNegrita $cTexto))
$segNotif = New-Segmentos $sub 214 0 @(@{ Texto = 'Sí'; Valor = 'si' }, @{ Texto = 'No'; Valor = 'no' }) {
    param($v)
    Notificaciones-Activar ($v -eq 'si')
} 34
Segmentos-Marcar $segNotif 'no'
Agregar-Nota $sub 40 'Con "Sí", lo que te llega al celular aparece acá y como aviso de Windows, mientras el programa esté abierto.' 22
$listaNotif = New-ListaLinda $false 44 $fNormal 'Tocá "Sí" para empezar a ver las notificaciones del celular.'
$listaNotif.Location = New-Object System.Drawing.Point(0, 70)
$sub.Controls.Add((Reg $listaNotif 'full' 0 56))
$btnBorrarNotif = New-Boton 'Borrar lista' 200 44
$sub.Controls.Add((Reg $btnBorrarNotif 'h0' 46))

# ==========================================================
#   SECCIÓN: Herramientas (Útiles / Internet / Bloquear webs)
# ==========================================================
$sHer = Nueva-Seccion 'Herramientas' 'Herramientas' 'Pantalla, conexión e internet del celular.'
$pestHer = New-Pestanas $sHer 70 @('Útiles', 'Internet (DNS)', 'Bloquear webs')

$sub = $pestHer.Paneles['Útiles']
$btnCaptura = Agregar-Fila $sub 0 'Captura de pantalla' 'Saca una foto de la pantalla del celular y la guarda en la PC.'
$btnGrabar = Agregar-Fila $sub 58 'Grabar pantalla' 'Graba un video de lo que pasa en la pantalla (hasta 3 minutos) y lo guarda en la PC.'
$btnEspejo = Agregar-Fila $sub 116 'Ver el celular en la PC' 'Ves la pantalla en vivo y lo manejás con el mouse. Ahí también funciona copiar y pegar entre los dos.'
$btnWifi = Agregar-Fila $sub 174 'Conectar sin cable' 'Después de conectarlo una vez por cable, lo usás por WiFi (misma red que la PC).'
Agregar-Interruptor $sub 232 'dnd' 'No molestar' 'El celular deja de sonar y vibrar. Las alarmas siguen sonando.' { $null = Iniciar-Tarea $tSilencio 'on' } { $null = Iniciar-Tarea $tSilencio 'off' }
$btnInforme = Agregar-Fila $sub 298 'Informe del celular' 'Un resumen con todos los datos del celular. Sirve para venderlo o llevarlo a arreglar.'
Agregar-Nota $sub 358 'Las capturas, grabaciones e informes se guardan en la carpeta de "Espacio > Del celular a la PC".' 40

$sub = $pestHer.Paneles['Internet (DNS)']
Agregar-Nota $sub 0 'El DNS es como la "guía telefónica" de internet. Cambiarlo puede hacer que las páginas abran más rápido o bloquear publicidad. El violeta es el que usás ahora.' 42
$DnsOpciones = @(
    @{ H = ''; T = 'Automático'; D = 'El de tu WiFi o compañía. Es lo normal.' }
    @{ H = 'one.one.one.one'; T = 'Rápido (Cloudflare)'; D = 'Suele abrir las páginas más rápido y es más privado.' }
    @{ H = 'dns.google'; T = 'Google'; D = 'Rápido y estable.' }
    @{ H = 'dns.adguard-dns.com'; T = 'Sin publicidad (AdGuard)'; D = 'Bloquea gran parte de la publicidad en apps y páginas.' }
    @{ H = 'adult-filter-dns.cleanbrowsing.org'; T = 'Familiar (bloquea adultos)'; D = 'Bloquea las páginas para adultos. No restringe YouTube ni Google.' }
)
$botonesDns = @{}
$yd = 50
foreach ($o in $DnsOpciones) {
    $b = Agregar-Fila $sub $yd $o.T $o.D
    $b.Tag = $o.H
    $b.Add_Click({ $null = Iniciar-Tarea $tDns $this.Tag })
    $botonesDns[$o.H] = $b
    $yd += 56
}
Agregar-Nota $sub ($yd + 4) 'Si alguna red WiFi (de bar, hotel, etc.) no te deja entrar, volvé a "Automático".' 22

$sub = $pestHer.Paneles['Bloquear webs']
Agregar-Nota $sub 0 'Android no deja bloquear páginas una por una desde la PC. La forma gratis y fácil es NextDNS: armás tu lista de páginas bloqueadas en su web y el celular la usa.' 42
$pasosNext = New-Texto ("1.  Tocá ""Abrir NextDNS"" y creá una cuenta gratis.`n2.  En ""Denylist"" agregá las páginas a bloquear (ej: tiktok.com).`n3.  En ""Setup"" copiá tu ""ID"" (algo como abc123).`n4.  Pegalo acá abajo y tocá ""Activar bloqueo"".") 0 50 400 96 $fNormal $cTexto
$sub.Controls.Add((Reg $pasosNext 'full'))
$btnAbrirNext = New-Boton 'Abrir NextDNS' 180 38
$btnAbrirNext.Location = New-Object System.Drawing.Point(0, 152)
$sub.Controls.Add($btnAbrirNext)
$sub.Controls.Add((New-Texto 'Tu ID de NextDNS:' 0 204 200 24 $fNegrita $cTexto))
$txtNext = New-Object System.Windows.Forms.TextBox
$txtNext.BackColor = $cPanel
$txtNext.ForeColor = $cTexto
$txtNext.BorderStyle = 'FixedSingle'
$txtNext.Font = New-Object System.Drawing.Font('Segoe UI', 12)
$txtNext.Location = New-Object System.Drawing.Point(0, 232)
$sub.Controls.Add((Reg $txtNext 'full'))
$btnActNext = New-Boton 'Activar bloqueo' 200 44 $true
$btnActNext.Location = New-Object System.Drawing.Point(0, 280)
$sub.Controls.Add((Reg $btnActNext 'h0'))
$btnQuitarNext = New-Boton 'Quitar bloqueo' 200 44
$btnQuitarNext.Location = New-Object System.Drawing.Point(0, 280)
$sub.Controls.Add((Reg $btnQuitarNext 'h1'))
Agregar-Nota $sub 334 'Para bloquear solo publicidad o páginas para adultos sin crear cuenta, usá la pestaña "Internet (DNS)".' 40

# ==========================================================
#   Cartel propio de la app (avisos y confirmaciones)
# ==========================================================
$capa = New-Object System.Windows.Forms.Panel
$capa.BackColor = $cLogFondo
$capa.Visible = $false
$tarjetaCapa = New-Object System.Windows.Forms.Panel
$tarjetaCapa.Size = New-Object System.Drawing.Size(560, 260)
$tarjetaCapa.BackColor = $cPanel
$bordeCapa = New-Object System.Windows.Forms.Panel
$bordeCapa.Dock = 'Top'
$bordeCapa.Height = 4
$bordeCapa.BackColor = $cAcento
$tarjetaCapa.Controls.Add($bordeCapa)
$lblCapa = New-Texto '' 28 28 504 150 $fNormal $cTexto
$tarjetaCapa.Controls.Add($lblCapa)
$btnNo = New-Boton 'Cancelar' 240 46
$btnSi = New-Boton 'Aceptar' 240 46 $true
$tarjetaCapa.Controls.Add($btnNo)
$tarjetaCapa.Controls.Add($btnSi)
$capa.Controls.Add($tarjetaCapa)
$form.Controls.Add($capa)
$script:AccionCapa = $null

function Centrar-Capa {
    $tarjetaCapa.Left = [int](($capa.Width - $tarjetaCapa.Width) / 2)
    $tarjetaCapa.Top = [int](($capa.Height - $tarjetaCapa.Height) / 2)
}
function Mostrar-Confirmacion([string]$texto, [string]$si, [scriptblock]$alAceptar) {
    $lblCapa.Text = $texto
    $alto = [System.Windows.Forms.TextRenderer]::MeasureText($texto, $fNormal, (New-Object System.Drawing.Size(504, 2000)), [System.Windows.Forms.TextFormatFlags]'WordBreak').Height
    $lblCapa.Height = [Math]::Max(40, $alto + 6)
    $btnNo.Location = New-Object System.Drawing.Point(28, ($lblCapa.Bottom + 22))
    $btnSi.Location = New-Object System.Drawing.Point(292, ($lblCapa.Bottom + 22))
    $tarjetaCapa.Height = $btnSi.Bottom + 26
    $btnSi.Text = $si
    $btnNo.Visible = $true
    $script:AccionCapa = $alAceptar
    $capa.Location = New-Object System.Drawing.Point(0, 0)
    $capa.Size = $form.ClientSize
    Centrar-Capa
    $capa.Visible = $true
    $capa.BringToFront()
    [void]$btnSi.Focus()
}
function Mostrar-Aviso([string]$texto) {
    Mostrar-Confirmacion $texto 'Entendido' $null
    $btnNo.Visible = $false
    $btnSi.Left = [int](($tarjetaCapa.Width - $btnSi.Width) / 2)
}
$btnSi.Add_Click({
    $capa.Visible = $false
    $accion = $script:AccionCapa
    $script:AccionCapa = $null
    if ($accion) { & $accion }
})
$btnNo.Add_Click({ $capa.Visible = $false; $script:AccionCapa = $null })
$form.Add_KeyDown({
    param($s, $e)
    if ($capa.Visible -and $e.KeyCode -eq 'Escape') { $capa.Visible = $false; $script:AccionCapa = $null; $e.Handled = $true }
})

# ==========================================================
#   SECCIÓN: Fotos y videos (pasar entre celular y PC)
# ==========================================================
$CarpetaFotos = [IO.Path]::Combine([Environment]::GetFolderPath('MyPictures'), 'Del celular')
$fIconoG = $fNegrita
try { if ([System.Drawing.FontFamily]::Families | Where-Object { $_.Name -eq 'Segoe MDL2 Assets' }) { $fIconoG = New-Object System.Drawing.Font('Segoe MDL2 Assets', 34) } } catch {}
if (-not $fIconos) { $fIconos = $fNegrita }
$Sync.CacheMini = [IO.Path]::Combine($env:LOCALAPPDATA, 'OptimizadorPC', 'miniaturas')
$Sync.MiniCola = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
$script:SelFotos = @{}
$script:TilesFotos = @{}
$script:FotoDown = $null
$script:Mini = $null
$script:FotosCargadas = $false
$script:GridOff = 0; $script:GridH = 0

$tFotosListar = {
    Log ''
    Paso 'Buscando fotos y videos en el celular' 30
    $res = New-Object System.Collections.ArrayList
    $vistos = @{}
    foreach ($par in @(@('content://media/external/images/media', $false), @('content://media/external/video/media', $true))) {
        $uri = $par[0]; $vid = [bool]$par[1]
        $sal = Ejecutar ('shell content query --uri ' + $uri + ' --sort "date_added DESC LIMIT 150"')
        foreach ($l in $sal) {
            $m = [regex]::Match([string]$l, '_data=(.+?),\s')
            if (-not $m.Success) { continue }
            $ruta = $m.Groups[1].Value.Trim()
            if ($vistos.ContainsKey($ruta)) { continue }
            $tam = 0.0; $mt = [regex]::Match([string]$l, '_size=(\d+)'); if ($mt.Success) { $tam = [double]$mt.Groups[1].Value }
            $vistos[$ruta] = 1
            [void]$res.Add(@{ P = $ruta; S = $tam; V = $vid; N = [IO.Path]::GetFileName($ruta) })
        }
    }
    if ($res.Count -eq 0) {
        $sal = Ejecutar 'shell find /sdcard/DCIM /sdcard/Pictures /sdcard/Download -type f'
        foreach ($l in $sal) {
            $r = ([string]$l).Trim(); $low = $r.ToLower()
            $vid = ($low -match '\.(mp4|mov|mkv|3gp|webm)$')
            if (-not ($vid -or $low -match '\.(jpg|jpeg|png|webp|gif|heic)$')) { continue }
            if ($vistos.ContainsKey($r)) { continue }; $vistos[$r] = 1
            [void]$res.Add(@{ P = $r; S = 0.0; V = $vid; N = [IO.Path]::GetFileName($r) })
        }
    }
    $Sync.Datos = @($res | Select-Object -First 90)
    Paso ('Listo! ' + $Sync.Datos.Count + ' fotos y videos') 100
}

$tFotosMini = {
    try { Add-Type -AssemblyName System.Drawing } catch {}
    $cache = $Sync.CacheMini
    [void][IO.Directory]::CreateDirectory($cache)
    $tmp = [IO.Path]::Combine($env:TEMP, 'opt_minis')
    [void][IO.Directory]::CreateDirectory($tmp)
    foreach ($it in @($Sync.MediaFotos)) {
        if ($Sync.PararMini) { break }
        if ($it.V) { continue }
        $clave = ([string]$it.P + '|' + [string]$it.S)
        $hash = [BitConverter]::ToString([Security.Cryptography.MD5]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($clave))).Replace('-', '')
        $thumb = [IO.Path]::Combine($cache, $hash + '.jpg')
        if (-not (Test-Path -LiteralPath $thumb)) {
            $dest = [IO.Path]::Combine($tmp, $hash + [IO.Path]::GetExtension($it.P))
            $null = Ejecutar ('pull "' + $it.P + '" "' + $dest + '"')
            if (Test-Path -LiteralPath $dest) {
                try {
                    $img = [System.Drawing.Image]::FromFile($dest)
                    $lado = 220.0
                    $esc = [Math]::Min($lado / $img.Width, $lado / $img.Height)
                    $w = [Math]::Max(1, [int]($img.Width * $esc)); $h = [Math]::Max(1, [int]($img.Height * $esc))
                    $bmp = New-Object System.Drawing.Bitmap($w, $h)
                    $g = [System.Drawing.Graphics]::FromImage($bmp)
                    $g.InterpolationMode = 'HighQualityBicubic'
                    $g.DrawImage($img, 0, 0, $w, $h)
                    $g.Dispose(); $img.Dispose()
                    $bmp.Save($thumb, [System.Drawing.Imaging.ImageFormat]::Jpeg)
                    $bmp.Dispose()
                } catch {}
                Remove-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
            }
        }
        if (Test-Path -LiteralPath $thumb) { $Sync.MiniCola.Enqueue(@{ P = $it.P; F = $thumb }) }
    }
}

$tFotosPull = {
    Log ''
    $arch = @($Arg.Files); $dest = $Arg.Dest
    [void][IO.Directory]::CreateDirectory($dest)
    $i = 0
    foreach ($p in $arch) {
        $i++
        Paso ('Pasando ' + $i + ' de ' + $arch.Count + ' a la PC') ([int](100 * $i / [Math]::Max(1, $arch.Count)))
        $null = Ejecutar ('pull "' + $p + '" "' + $dest + '"') -EnVivo
    }
    Paso ('Listo! ' + $arch.Count + ' pasados a la PC') 100
}

$tFotosPush = {
    Log ''
    $arch = @($Arg.Files); $destF = $Arg.DestF
    $null = Ejecutar ('shell mkdir -p "' + $destF + '"')
    $i = 0
    foreach ($p in $arch) {
        $i++
        Paso ('Mandando ' + $i + ' de ' + $arch.Count + ' al celular') ([int](100 * $i / [Math]::Max(1, $arch.Count)))
        $null = Ejecutar ('push "' + $p + '" "' + $destF + '/"') -EnVivo
        $nom = [IO.Path]::GetFileName($p)
        $null = Ejecutar ('shell am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d "file://' + $destF + '/' + $nom + '"')
    }
    Paso ('Listo! ' + $arch.Count + ' mandados al celular') 100
}

$sFotos = Nueva-Seccion 'Fotos y videos' 'Fotos y videos' 'Pasá fotos y videos entre el celular y la PC.'

$segFotos = New-Segmentos $sFotos 0 70 @(@{ Texto = 'Del celular a la PC'; Valor = 'traer' }, @{ Texto = 'De la PC al celular'; Valor = 'mandar' }) { param($v) Modo-Fotos $v } 36
Segmentos-Marcar $segFotos 'traer'

# --- Traer (celular -> PC) ---
$gridFotos = New-Object System.Windows.Forms.Panel
$gridFotos.BackColor = $cFondo
Doble-Buffer $gridFotos
$sFotos.Controls.Add($gridFotos)
$barGrid = New-Object System.Windows.Forms.Panel
$barGrid.Width = 4; $barGrid.BackColor = $cAcentoSuave; $barGrid.Visible = $false
$gridFotos.Controls.Add($barGrid)

$lblFotosVacio = New-Texto 'Tocá "Actualizar" para ver tus fotos y videos.' 0 0 360 24 $fDesc $cTexto2
$gridFotos.Controls.Add($lblFotosVacio)

$cuadroCarpeta = New-Object System.Windows.Forms.Panel
$cuadroCarpeta.BackColor = $cPanel
$cuadroCarpeta.AllowDrop = $true
Doble-Buffer $cuadroCarpeta
$cuadroCarpeta.Add_Paint({
    param($s, $e)
    $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
    $r = Ruta-Redonda 1 1 ($s.Width - 3) ($s.Height - 3) 16
    $pb = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(24, $cAcento)); $g.FillPath($pb, $r); $pb.Dispose()
    $pen = New-Object System.Drawing.Pen($cAcento, 2); $pen.DashStyle = 'Dash'; $g.DrawPath($pen, $r); $pen.Dispose(); $r.Dispose()
    [System.Windows.Forms.TextRenderer]::DrawText($g, [string][char]0xE8B7, $fIconoG, (New-Object System.Drawing.Rectangle(0, 24, $s.Width, 54)), $cAmarillo, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, NoPrefix')
    [System.Windows.Forms.TextRenderer]::DrawText($g, 'Carpeta en la PC', $fNegrita, (New-Object System.Drawing.Rectangle(10, 84, $s.Width - 20, 22)), $cTexto, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, NoPrefix')
    [System.Windows.Forms.TextRenderer]::DrawText($g, $script:TextoCarpeta, $fChica, (New-Object System.Drawing.Rectangle(12, 108, $s.Width - 24, 34)), $cTexto2, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, WordBreak, NoPrefix')
    [System.Windows.Forms.TextRenderer]::DrawText($g, 'Soltá acá las fotos', $fChica, (New-Object System.Drawing.Rectangle(10, ($s.Height - 30), $s.Width - 20, 20)), $cAcentoSuave, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, NoPrefix')
})
$cuadroCarpeta.Add_DragEnter({ param($s, $e) if ($e.Data.GetDataPresent('OptFotos')) { $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy } })
$cuadroCarpeta.Add_DragDrop({ param($s, $e) $p = @(([string]$e.Data.GetData('OptFotos')) -split "`n" | Where-Object { $_ }); Pasar-ALaPC $p })
$sFotos.Controls.Add($cuadroCarpeta)

$btnCambiarCarpeta = New-Boton 'Cambiar carpeta' 130 34
$btnCambiarCarpeta.Add_Click({
    $d = New-Object System.Windows.Forms.FolderBrowserDialog
    $d.Description = 'Elegí a qué carpeta de la PC pasar las fotos'
    if (Test-Path -LiteralPath $CarpetaFotos) { $d.SelectedPath = $CarpetaFotos }
    if ($d.ShowDialog() -eq 'OK') { $script:CarpetaElegida = $d.SelectedPath; $script:TextoCarpeta = $d.SelectedPath; $cuadroCarpeta.Invalidate() }
})
$sFotos.Controls.Add($btnCambiarCarpeta)
$btnPasarPC = New-Boton 'Pasar elegidas' 130 34 $true
$btnPasarPC.Add_Click({ $sel = @($script:SelFotos.Keys); if ($sel.Count -eq 0) { Mostrar-Aviso 'Tocá primero las fotos que quieras pasar.'; return }; Pasar-ALaPC $sel })
$sFotos.Controls.Add($btnPasarPC)
$lblConteoFotos = New-Texto '' 0 0 250 20 $fChica $cTexto2
$sFotos.Controls.Add($lblConteoFotos)
$btnActFotos = New-Boton 'Actualizar' 110 32
$btnActFotos.Add_Click({ Cargar-Fotos })
$sFotos.Controls.Add($btnActFotos)

# --- Mandar (PC -> celular) ---
$zonaPC = New-Object System.Windows.Forms.Panel
$zonaPC.BackColor = $cPanel
$zonaPC.AllowDrop = $true
$zonaPC.Visible = $false
Doble-Buffer $zonaPC
$zonaPC.Add_Paint({
    param($s, $e)
    $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
    $r = Ruta-Redonda 1 1 ($s.Width - 3) ($s.Height - 3) 16
    $pb = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(24, $cAcento)); $g.FillPath($pb, $r); $pb.Dispose()
    $pen = New-Object System.Drawing.Pen($cAcento, 2); $pen.DashStyle = 'Dash'; $g.DrawPath($pen, $r); $pen.Dispose(); $r.Dispose()
    [System.Windows.Forms.TextRenderer]::DrawText($g, [string][char]0xE898, $fIconoG, (New-Object System.Drawing.Rectangle(0, 40, $s.Width, 60)), $cAcentoSuave, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, NoPrefix')
    [System.Windows.Forms.TextRenderer]::DrawText($g, 'Arrastrá acá fotos, videos o archivos de tu PC', $fSub, (New-Object System.Drawing.Rectangle(20, 120, $s.Width - 40, 26)), $cTexto, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, NoPrefix')
    [System.Windows.Forms.TextRenderer]::DrawText($g, 'Se guardan en el celular, en la carpeta Download.', $fChica, (New-Object System.Drawing.Rectangle(20, 150, $s.Width - 40, 22)), $cTexto2, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, NoPrefix')
})
$zonaPC.Add_DragEnter({ param($s, $e) if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy } })
$zonaPC.Add_DragDrop({ param($s, $e) $fs = @($e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)); Mandar-AlCelular $fs })
$sFotos.Controls.Add($zonaPC)
$btnElegirPC = New-Boton 'Elegir archivos de la PC' 220 36 $true
$btnElegirPC.Visible = $false
$btnElegirPC.Add_Click({
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Multiselect = $true
    $d.Title = 'Elegí fotos, videos o archivos para mandar al celular'
    if ($d.ShowDialog() -eq 'OK') { Mandar-AlCelular @($d.FileNames) }
})
$sFotos.Controls.Add($btnElegirPC)

$script:CarpetaElegida = $CarpetaFotos
$script:TextoCarpeta = $CarpetaFotos

function Modo-Fotos([string]$v) {
    $traer = ($v -ne 'mandar')
    foreach ($c in @($gridFotos, $cuadroCarpeta, $btnCambiarCarpeta, $btnPasarPC, $lblConteoFotos, $btnActFotos)) { $c.Visible = $traer }
    foreach ($c in @($zonaPC, $btnElegirPC)) { $c.Visible = (-not $traer) }
    if ($traer -and $lblFotosVacio) { $lblFotosVacio.Visible = ($script:TilesFotos.Count -eq 0) }
    Lay-Fotos
    if ($traer -and -not $script:FotosCargadas) { Cargar-Fotos }
}

function Lay-Fotos {
    $W = $sFotos.ClientSize.Width
    $H = $sFotos.ClientSize.Height
    if ($W -lt 60) { return }
    $y0 = 118
    $anchoCuadro = 250
    $gx = 24
    if ($segFotos.Valor -ne 'mandar') {
        $gridFotos.SetBounds($gx, $y0, [Math]::Max(120, $W - $gx - $anchoCuadro - 24 - $gx), ($H - $y0 - 16))
        $cx = $W - $anchoCuadro - $gx
        $cuadroCarpeta.SetBounds($cx, $y0, $anchoCuadro, 230)
        $btnCambiarCarpeta.SetBounds($cx, ($y0 + 242), 120, 34)
        $btnPasarPC.SetBounds(($cx + 128), ($y0 + 242), ($anchoCuadro - 128), 34)
        $lblConteoFotos.SetBounds($cx, ($y0 + 284), $anchoCuadro, 20)
        $btnActFotos.SetBounds($gx, ($y0 - 40), 110, 32)
        $lblFotosVacio.SetBounds(10, 10, ($gridFotos.Width - 20), 24)
        Grid-Scroll 0
    } else {
        $zonaPC.SetBounds($gx, $y0, ($W - 2 * $gx), ($H - $y0 - 80))
        $btnElegirPC.SetBounds($gx, ($H - 56), 240, 36)
    }
}
$sFotos.Add_Resize({ Lay-Fotos })

function Actualizar-ConteoFotos {
    $n = @($script:SelFotos.Keys).Count
    if ($n -eq 0) { $lblConteoFotos.Text = 'Tocá las fotos para elegirlas'; $btnPasarPC.Text = 'Pasar elegidas' }
    else { $lblConteoFotos.Text = "$n elegidas"; $btnPasarPC.Text = "Pasar $n elegidas" }
    $btnPasarPC.Invalidate()
}
function Refrescar-SelFotos { foreach ($t in @($script:TilesFotos.Values)) { $t.Invalidate() }; Actualizar-ConteoFotos }

function Grid-Scroll([int]$delta) {
    $vis = $gridFotos.ClientSize.Height
    if ($vis -lt 10) { return }
    $cols = [Math]::Max(1, [int](($gridFotos.ClientSize.Width - 12) / 120))
    $filas = [Math]::Ceiling([double]$script:TilesFotos.Count / $cols)
    $script:GridH = [int]($filas * 120 + 12)
    $max = [Math]::Max(0, $script:GridH - $vis)
    $script:GridOff = [Math]::Max(0, [Math]::Min($max, $script:GridOff + $delta))
    $i = 0
    foreach ($t in @($script:OrdenTiles)) {
        $cx = 6 + ($i % $cols) * 120
        $cy = 6 + [int]($i / $cols) * 120 - $script:GridOff
        $t.SetBounds($cx, $cy, 108, 108)
        $i++
    }
    if ($max -gt 0) {
        $bh = [Math]::Max(30, [int]($vis * $vis / $script:GridH))
        $barGrid.SetBounds(($gridFotos.ClientSize.Width - 5), [int](($vis - $bh) * $script:GridOff / $max), 4, $bh)
        $barGrid.Visible = $true; $barGrid.BringToFront()
    } else { $barGrid.Visible = $false }
}

function Nueva-Tile($it) {
    $t = New-Object System.Windows.Forms.Panel
    $t.Size = New-Object System.Drawing.Size(108, 108)
    $t.Cursor = [System.Windows.Forms.Cursors]::Hand
    $t.Tag = @{ P = $it.P; V = $it.V; Img = $null; N = $it.N }
    Doble-Buffer $t
    $t.Add_Paint({
        param($s, $e)
        $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
        $g.Clear($cFondo)
        $d = $s.Tag
        $r = Ruta-Redonda 0 0 ($s.Width - 1) ($s.Height - 1) 10
        if ($d.Img) {
            $g.SetClip($r)
            $iw = $d.Img.Width; $ih = $d.Img.Height
            $esc = [Math]::Max($s.Width / $iw, $s.Height / $ih)
            $nw = $iw * $esc; $nh = $ih * $esc
            $g.DrawImage($d.Img, [single](($s.Width - $nw) / 2), [single](($s.Height - $nh) / 2), [single]$nw, [single]$nh)
            $g.ResetClip()
        } else {
            $g.FillPath((Pincel $cPanel2), $r)
            [System.Windows.Forms.TextRenderer]::DrawText($g, [string][char]0xE91B, $fIconos, (New-Object System.Drawing.Rectangle(0, 0, $s.Width, $s.Height)), $cTexto2, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, NoPrefix')
        }
        if ($d.V) {
            $cb = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(150, 0, 0, 0))
            $g.FillEllipse($cb, ($s.Width / 2 - 16), ($s.Height / 2 - 16), 32, 32); $cb.Dispose()
            [System.Windows.Forms.TextRenderer]::DrawText($g, [string][char]0xE768, $fIconos, (New-Object System.Drawing.Rectangle(0, 0, $s.Width, $s.Height)), [System.Drawing.Color]::White, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, NoPrefix')
        }
        if ($script:SelFotos.ContainsKey($d.P)) {
            $pen = New-Object System.Drawing.Pen($cAcento, 3); $g.DrawPath($pen, $r); $pen.Dispose()
            $g.FillEllipse((Pincel $cAcento), 6, 6, 22, 22)
            [System.Windows.Forms.TextRenderer]::DrawText($g, [string][char]0xE73E, $fChica, (New-Object System.Drawing.Rectangle(6, 6, 22, 22)), [System.Drawing.Color]::White, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, NoPrefix')
        }
        $r.Dispose()
    })
    $t.Add_MouseDown({ param($s, $e) $script:FotoDown = @{ X = $e.X; Y = $e.Y; P = $s.Tag.P; Drag = $false } })
    $t.Add_MouseMove({
        param($s, $e)
        if ($null -eq $script:FotoDown) { return }
        if ([Math]::Abs($e.X - $script:FotoDown.X) -lt 6 -and [Math]::Abs($e.Y - $script:FotoDown.Y) -lt 6) { return }
        $script:FotoDown = $null
        if (-not $script:SelFotos.ContainsKey($s.Tag.P)) { $script:SelFotos.Clear(); $script:SelFotos[$s.Tag.P] = $true; Refrescar-SelFotos }
        $paths = @($script:SelFotos.Keys) -join "`n"
        $do = New-Object System.Windows.Forms.DataObject
        $do.SetData('OptFotos', $paths)
        [void]$s.DoDragDrop($do, [System.Windows.Forms.DragDropEffects]::Copy)
    })
    $t.Add_MouseUp({
        param($s, $e)
        if ($null -ne $script:FotoDown -and -not $script:FotoDown.Drag) {
            if ($script:SelFotos.ContainsKey($s.Tag.P)) { [void]$script:SelFotos.Remove($s.Tag.P) } else { $script:SelFotos[$s.Tag.P] = $true }
            $s.Invalidate(); Actualizar-ConteoFotos
        }
        $script:FotoDown = $null
    })
    $t.Add_MouseWheel({ param($s, $e) Grid-Scroll ([int](-$e.Delta / 120 * 80)) })
    return $t
}

function Construir-Grilla {
    foreach ($t in @($script:TilesFotos.Values)) { $gridFotos.Controls.Remove($t); $t.Dispose() }
    $script:TilesFotos = @{}
    $script:OrdenTiles = New-Object System.Collections.ArrayList
    $script:SelFotos = @{}
    $script:GridOff = 0
    foreach ($it in @($Sync.Datos)) {
        $t = Nueva-Tile $it
        $gridFotos.Controls.Add($t)
        $script:TilesFotos[$it.P] = $t
        [void]$script:OrdenTiles.Add($t)
    }
    $lblFotosVacio.Visible = ($script:TilesFotos.Count -eq 0)
    if ($script:TilesFotos.Count -eq 0) { $lblFotosVacio.Text = 'No encontré fotos ni videos (¿el celular está conectado?).' }
    Actualizar-ConteoFotos
    Grid-Scroll 0
}

function Cargar-Fotos {
    if ($Sync.Ocupado) { return }
    if (-not (Iniciar-Tarea $tFotosListar $null {
        Construir-Grilla
        $script:FotosCargadas = $true
        Iniciar-Mini
    })) { return }
}

function Iniciar-Mini {
    if ($script:Mini) { return }
    $Sync.MediaFotos = @($Sync.Datos)
    $Sync.PararMini = $false
    $rs = [runspacefactory]::CreateRunspace()
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Sync', $Sync)
    $rs.SessionStateProxy.SetVariable('AdbPath', $AdbPath)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $null = $ps.AddScript($Ayudantes.ToString() + "`n" + $tFotosMini.ToString())
    $script:Mini = @{ PS = $ps; RS = $rs; H = $ps.BeginInvoke() }
}

function Pasar-ALaPC($paths) {
    $p = @($paths | Where-Object { $_ })
    if ($p.Count -eq 0) { return }
    $null = Iniciar-Tarea $tFotosPull @{ Files = $p; Dest = $script:CarpetaElegida } {
        Mostrar-Aviso ('Listo. Las fotos quedaron en:' + "`n" + $script:CarpetaElegida)
    }
}

function Mandar-AlCelular($archivos) {
    $fs = @($archivos | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) })
    if ($fs.Count -eq 0) { Mostrar-Aviso 'No elegiste archivos (o arrastraste una carpeta en vez de archivos).'; return }
    $null = Iniciar-Tarea $tFotosPush @{ Files = $fs; DestF = '/sdcard/Download' } {
        Mostrar-Aviso 'Listo. Los archivos quedaron en el celular, en la carpeta Download.'
    }
}

# ==========================================================
#   SECCIÓN: Bloqueo (Telegram + filtro de adultos)
# ==========================================================
$sBloqueo = Nueva-Seccion 'Bloqueo' 'Bloqueo' 'Pon tu NextDNS en el celular (bloquea porno y Telegram) y sacá Telegram del teléfono.'

$lblFiltroT = New-Texto 'Filtro NextDNS (porno + Telegram)' 0 76 400 24 $fNegrita $cTexto
$sBloqueo.Controls.Add((Reg $lblFiltroT 'full'))
$lblFiltroD = New-Texto 'Pone tu NextDNS en el celular. Bloquea lo que configuraste (porno, Telegram, apuestas) por WiFi y datos. Mientras el celu esté conectado a la PC, si lo sacás se vuelve a poner solo.' 0 102 400 50 $fChica $cTexto2
$sBloqueo.Controls.Add((Reg $lblFiltroD 'full'))
$lblFiltroEst = New-Texto 'Revisando...' 0 156 400 22 $fChica $cTexto2
$sBloqueo.Controls.Add((Reg $lblFiltroEst 'full'))
$btnFiltroOn = New-Boton 'Activar en el celu' 200 42 $true
$btnFiltroOn.Location = New-Object System.Drawing.Point(0, 186)
$sBloqueo.Controls.Add((Reg $btnFiltroOn 'h0'))
$btnFiltroOff = New-Boton 'Desactivar' 200 42
$btnFiltroOff.Location = New-Object System.Drawing.Point(0, 186)
$sBloqueo.Controls.Add((Reg $btnFiltroOff 'h1'))

$lblTgT = New-Texto 'Telegram' 0 252 400 24 $fNegrita $cTexto
$sBloqueo.Controls.Add((Reg $lblTgT 'full'))
$lblTgD = New-Texto 'Saca Telegram del celular para que no lo puedas usar.' 0 278 400 22 $fChica $cTexto2
$sBloqueo.Controls.Add((Reg $lblTgD 'full'))
$lblTgEst = New-Texto 'Revisando...' 0 304 400 22 $fChica $cTexto2
$sBloqueo.Controls.Add((Reg $lblTgEst 'full'))
$btnSacarTg = New-Boton 'Sacar Telegram del celular' 300 42 $true
$btnSacarTg.Location = New-Object System.Drawing.Point(0, 334)
$sBloqueo.Controls.Add((Reg $btnSacarTg 'full'))

$lblBloqNota = New-Texto 'Aviso: esto vale mientras el celu está enchufado a la PC. Si lo sacás con el celu desenchufado, la PC no lo puede reponer hasta que lo vuelvas a conectar. Para un candado de verdad en el celu hace falta algo en el propio teléfono (ej. control parental con otra persona).' 0 390 400 66 $fChica $cAmarillo
$sBloqueo.Controls.Add((Reg $lblBloqNota 'full'))

function Pintar-Bloqueo {
    $d = $Sync.Datos; if (-not $d) { return }
    if ($d.Filtro) { $lblFiltroEst.Text = 'Estado: activado (NextDNS puesto en el celu)'; $lblFiltroEst.ForeColor = $cVerde } else { $lblFiltroEst.Text = 'Estado: desactivado'; $lblFiltroEst.ForeColor = $cTexto2 }
    if ($d.Telegram) { $lblTgEst.Text = 'Estado: está instalado en el celular'; $lblTgEst.ForeColor = $cAmarillo } else { $lblTgEst.Text = 'Estado: no está instalado'; $lblTgEst.ForeColor = $cVerde }
}
function Cargar-Bloqueo {
    $lblFiltroEst.Text = 'Revisando...'; $lblFiltroEst.ForeColor = $cTexto2
    $lblTgEst.Text = 'Revisando...'; $lblTgEst.ForeColor = $cTexto2
    $null = Iniciar-Tarea $tBloqEstado $null { Pintar-Bloqueo }
}
$btnFiltroOn.Add_Click({
        $script:Datos.NextDnsOn = $true; Guardar-Datos
        $null = Iniciar-Tarea $tBloqAdultos @{ On = $true; Host = [string]$script:Datos.NextDnsHost } { Cargar-Bloqueo }
    })
$btnFiltroOff.Add_Click({
        $script:Datos.NextDnsOn = $false; Guardar-Datos
        $null = Iniciar-Tarea $tBloqAdultos @{ On = $false } { Cargar-Bloqueo }
    })
$btnSacarTg.Add_Click({
        Mostrar-Confirmacion ('¿Sacar Telegram del celular?' + "`n`n" + 'Se desinstala del teléfono. Si algún día cambiás de idea, lo podés reinstalar desde la tienda.') 'Sí, sacar' { $null = Iniciar-Tarea $tSacarTelegram $null { Cargar-Bloqueo } }
    })

# ==========================================================
#   Lógica de la ventana
# ==========================================================
$script:SeccionActual = $null
function Mostrar-Seccion([string]$nombre) {
    Cerrar-Menu
    $script:SeccionActual = $nombre
    foreach ($k in $secciones.Keys) { $secciones[$k].Visible = ($k -eq $nombre) }
    Ajustar-Derecha
    foreach ($k in $botonesMenu.Keys) {
        $m = $botonesMenu[$k]
        if ($k -eq $nombre) { $m.T.ForeColor = $cTexto; $m.I.ForeColor = $cAcentoSuave }
        else { $m.T.ForeColor = $cTexto2; $m.I.ForeColor = $cTexto2 }
        $m.P.Invalidate()
    }
    Aplicar-Layout
    switch ($nombre) {
        'Fotos y videos' { Modo-Fotos $segFotos.Valor; if (-not $script:FotosCargadas) { Cargar-Fotos } }
        'Bloqueo' { Cargar-Bloqueo }
        'Apps' { Auto-CargarApps $pestApps.Actual }
        'Velocidad' { Auto-CargarApps $pestVel.Actual }
        'Batería' { Auto-CargarApps $pestBat.Actual }
        'Espacio' { Auto-CargarApps $pestEsp.Actual }
        'Productividad' { Auto-CargarApps $pestProd.Actual }
        'Resumen' { Lay-Inicio; Llenar-Estado; Llenar-Historial }
    }
}

$script:Modelo = $null
$script:ModoWifi = $false
function Revisar-Conexion {
    if (-not (Test-Path -LiteralPath $AdbPath)) { $lblConexion.Text = 'Falta la carpeta platform-tools'; $lblConexion.ForeColor = $cRojo; return $false }
    $s = ((Ejecutar 'get-state') -join ' ').Trim()
    if ($s -notmatch '^device' -and -not $script:ModoWifi) {
        # Si hay más de un celular, o el elegido ya no está, se usa el que está por cable
        $elegido = $null
        foreach ($l in (Ejecutar 'devices')) { if ($l -match '^(\S+)\s+device$' -and $matches[1] -notmatch ':') { $elegido = $matches[1]; break } }
        if ($elegido -and $elegido -ne $env:ANDROID_SERIAL) {
            $env:ANDROID_SERIAL = $elegido; $script:Modelo = $null
            $s = ((Ejecutar 'get-state') -join ' ').Trim()
        } elseif (-not $elegido -and $env:ANDROID_SERIAL) {
            Remove-Item Env:ANDROID_SERIAL -ErrorAction SilentlyContinue
            $s = ((Ejecutar 'get-state') -join ' ').Trim()
        }
    }
    if ($s -match '^device') {
        if (-not $script:Modelo) { $script:Modelo = ((Ejecutar 'shell getprop ro.product.model') -join '').Trim() }
        if ($script:ModoWifi) { $lblConexion.Text = '●  Conectado sin cable: ' + $script:Modelo } else { $lblConexion.Text = '●  Conectado: ' + $script:Modelo }
        $lblConexion.ForeColor = $cVerde
        return $true
    }
    $script:Modelo = $null
    if ($script:ModoWifi) { $lblConexion.Text = '●  Se cortó el WiFi: tocá Reconectar'; $lblConexion.ForeColor = $cAmarillo }
    elseif ($s -match 'unauthorized') { $lblConexion.Text = '●  Tocá "Permitir" en el celular'; $lblConexion.ForeColor = $cAmarillo }
    elseif ($s -match 'more than one') { $lblConexion.Text = '●  Hay más de un celular conectado'; $lblConexion.ForeColor = $cAmarillo }
    else { $lblConexion.Text = '●  Celular no conectado'; $lblConexion.ForeColor = $cRojo }
    return $false
}

$script:Tarea = $null
$script:AlTerminar = $null
$script:InicioTarea = [DateTime]::Now
function Iniciar-Tarea([scriptblock]$trabajo, $argumento = $null, [scriptblock]$alTerminar = $null) {
    if ($Sync.Ocupado) { Mostrar-Aviso 'Esperá a que termine lo que se está haciendo ahora.'; return $false }
    if (-not (Revisar-Conexion)) {
        Mostrar-Aviso ("El celular no está conectado.`n`nRevisá que:`n1. El cable esté bien conectado.`n2. La ""Depuración USB"" esté activada.`n3. Hayas tocado ""Permitir"" en el celular.")
        return $false
    }
    $Sync.Ocupado = $true
    $Sync.Progreso = 0
    $Sync.Paso = 'Empezando...'
    $Sync.Datos = $null
    $script:InicioTarea = [DateTime]::Now
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'STA'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Sync', $Sync)
    $rs.SessionStateProxy.SetVariable('AdbPath', $AdbPath)
    $rs.SessionStateProxy.SetVariable('Arg', $argumento)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $null = $ps.AddScript($Ayudantes.ToString() + "`n" + $trabajo.ToString())
    $script:Tarea = @{ PS = $ps; RS = $rs; H = $ps.BeginInvoke() }
    $script:AlTerminar = $alTerminar
    $lblTrabajo.Text = 'Trabajando... no desconectes el cable'
    return $true
}

function Formato-Reloj([double]$seg) {
    $t = [TimeSpan]::FromSeconds([Math]::Floor($seg))
    if ($t.TotalHours -ge 1) { return ('{0}:{1:00}:{2:00}' -f [int][Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds) }
    return ('{0}:{1:00}' -f $t.Minutes, $t.Seconds)
}

function Formato-Tiempo([double]$seg) {
    if ($seg -lt 60) { return 'menos de 1 minuto' }
    $min = [int][Math]::Ceiling($seg / 60)
    if ($min -lt 60) { if ($min -eq 1) { return '1 minuto' } else { return ([string]$min + ' minutos') } }
    $h = [int][Math]::Floor($min / 60)
    return ([string]$h + ' h ' + ($min % 60) + ' min')
}

$script:Marquesina = 0
function Dibujar-Progreso {
    $w = $barra.Width
    if (-not $Sync.Ocupado) { return }
    $p = [double]$Sync.Progreso
    $lblPaso.Text = [string]$Sync.Paso
    $transcurrido = ([DateTime]::Now - $script:InicioTarea).TotalSeconds
    $lleva = 'Lleva ' + (Formato-Reloj $transcurrido)
    if ($p -ge 0) {
        $pe = [int][Math]::Floor([Math]::Min(100, $p))
        $relleno.Left = 0
        $relleno.Width = [int]($w * $pe / 100)
        $lblPct.Text = [string]$pe + '%'
        $lblFalta.Text = 'Falta ' + (100 - $pe) + '%'
        if ($pe -ge 3 -and $pe -lt 100 -and $transcurrido -gt 5) {
            $resta = $transcurrido * (100 - $p) / [Math]::Max(1, $p)
            $lblTiempo.Text = $lleva + '   ·   faltan aprox. ' + (Formato-Tiempo $resta)
        } else {
            $lblTiempo.Text = $lleva + '   ·   calculando cuánto falta...'
        }
    } else {
        $script:Marquesina = ($script:Marquesina + 16) % ($w + 180)
        $relleno.Width = 180
        $relleno.Left = $script:Marquesina - 180
        $lblPct.Text = '...'
        $lblFalta.Text = 'Trabajando'
        $lblTiempo.Text = $lleva + '   ·   sin porcentaje'
    }
}

function Mostrar-Terminado {
    $relleno.Left = 0
    $relleno.Width = $barra.Width
    $relleno.BackColor = $cVerde
    $lblPct.Text = '100%'
    $lblFalta.Text = 'Terminado'
    $seg = ([DateTime]::Now - $script:InicioTarea).TotalSeconds
    $lblTiempo.Text = 'Tardó ' + (Formato-Reloj $seg)
    $lblPaso.Text = [string]$Sync.Paso
}

function Llenar-Estado {
    $d = $Sync.EstadoVivo
    if (-not $d) { return }
    Llenar-Inicio $d
    $tarjetas['Memoria libre'].Text = $d.MEMT
    $tarjetas['Espacio libre'].Text = $d.ESP
    $bat = $d.BAT + '%'
    if ($d.TEMPC) { $bat += '  ' + $d.TEMPC + '°C' }
    $tarjetas['Batería'].Text = $bat
    $va = $null
    if ($d.ANIM -match '^1') { $tarjetas['Animaciones'].Text = 'Normales'; $va = '1' }
    elseif ($d.ANIM -match '^0(\.0)?$') { $tarjetas['Animaciones'].Text = 'Ninguna'; $va = '0' }
    elseif ($d.ANIM -match '^0') { $tarjetas['Animaciones'].Text = 'Rápidas'; $va = '0.5' }
    else { $tarjetas['Animaciones'].Text = $d.ANIM }
    if ($va) { Segmentos-Marcar $segAnim $va }
    $script:ZenOn = ([string]$d.ZEN -match '^[123]$')
    Poner-Interruptor 'dnd' $script:ZenOn
    Poner-Interruptor 'blur' ([string]$d.BLUR -eq '1')
    Poner-Interruptor 'noche' ([string]$d.NOCHE -eq 'yes')
    $pk = 0.0; $mn = 0.0
    [void][double]::TryParse([string]$d.PEAK, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$pk)
    [void][double]::TryParse([string]$d.MINR, [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$mn)
    Poner-Interruptor 'pantalla' ($mn -gt 60 -and $mn -ge $pk)
    Poner-Interruptor 'busquedas' ([string]$d.WSCAN -eq '0' -and [string]$d.BSCAN -eq '0')
    Poner-Interruptor 'juego' ([string]$d.JUEGO -eq '1')
    Poner-Interruptor 'oscurotodo' ([string]$d.FDARK -eq 'true')
    $to = 0; [void][int]::TryParse([string]$d.TOUT, [ref]$to)
    $to0 = 0; [void][int]::TryParse([string]$d.TOUT0, [ref]$to0)
    if ($to -gt 0) {
        $script:ToutActual = $to
        if ($to0 -gt 0) { $script:ToutOriginal = $to0 } else { $script:ToutOriginal = $to }
        Segmentos-Marcar $segTiempo ([string]$to)
        Actualizar-Estimado
    }
    Armar-Cambios $d
    $dnsActual = ''
    if ([string]$d.DNSM -eq 'hostname') { $dnsActual = [string]$d.DNSS }
    foreach ($k in @($botonesDns.Keys)) { Estilo-Boton $botonesDns[$k] ($k -eq $dnsActual) }
    if ($dnsActual -match 'nextdns') { $btnActNext.Text = 'Bloqueo activado (actualizar)' } else { $btnActNext.Text = 'Activar bloqueo' }
    if ($d.MOD) { $lblModelo.Text = $d.MOD + '  -  Android ' + $d.AND }
    $lblActualizado.Text = 'Actualizado ' + (Get-Date -Format 'HH:mm:ss')
}

# Actualiza el estado de arriba en segundo plano, sin trabar nada
$script:Refresco = $null
function Iniciar-Refresco {
    if ($script:Refresco) { return }
    if (-not $script:Modelo) { return }
    try { $Sync.NextDnsOn = [bool]$script:Datos.NextDnsOn; $Sync.NextHost = [string]$script:Datos.NextDnsHost } catch {}
    $rs = [runspacefactory]::CreateRunspace()
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Sync', $Sync)
    $rs.SessionStateProxy.SetVariable('AdbPath', $AdbPath)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $null = $ps.AddScript($Ayudantes.ToString() + "`n" + $tRefresco.ToString())
    $script:Refresco = @{ PS = $ps; RS = $rs; H = $ps.BeginInvoke() }
    $lblActualizado.Text = 'Actualizando...'
}

# ==========================================================
#   Listas de apps
# ==========================================================
# Si dos apps tienen el mismo nombre, se les agrega un dato para distinguirlas
function Nombres-Unicos($items) {
    $cuenta = @{}
    foreach ($it in $items) { $cuenta[$it.T] = 1 + [int]$cuenta[$it.T] }
    foreach ($it in $items) {
        if ($cuenta[$it.T] -gt 1) { $it.T = $it.T + '  (' + $it.D.P.Split('.')[-1] + ')' }
        $it.D.N = $it.T
    }
}

function Llenar-MisApps {
    try {
        $items = @()
        $viejas = 0
        foreach ($a in @($Sync.Datos)) {
            if ($null -eq $a) { continue }
            $dias = [int]$a['D']
            $cuando = 'Sin uso registrado'; $col = $cRojo
            if ($dias -eq 0) { $cuando = 'Usada hoy'; $col = $cVerde }
            elseif ($dias -eq 1) { $cuando = 'Usada ayer'; $col = $cVerde }
            elseif ($dias -gt 1) {
                $cuando = 'Hace ' + $dias + ' días'
                if ($dias -ge 90) { $col = $cRojo } elseif ($dias -ge 30) { $col = $cAmarillo } else { $col = $cVerde }
            }
            $g = 'usada'
            if ($dias -lt 0 -or $dias -ge 30) { $g = 'vieja'; $viejas++ }
            $txt = [string]$a['N']
            $items += , @{ T = $txt; E = $cuando; C = $col; G = $g; M = $false; D = @{ P = $a['P']; N = $txt; B = [double]$a['B'] } }
        }
        Nombres-Unicos $items
        foreach ($it in $items) { if ($it.D.B -gt 0) { $it.T = $it.T + '   ·   ' + (Tamano $it.D.B) } }
        Lista-Poner $aMis.Lista $items
        Segmentos-Textos $aMis.Filtro @{ '' = ('Todas (' + $items.Count + ')'); 'vieja' = ('Sin usar hace +30 días (' + $viejas + ')'); 'usada' = ('Usadas (' + ($items.Count - $viejas) + ')') }
    } catch { Log-Pantalla ('Error al mostrar la lista: ' + $_.Exception.Message) }
}

function Llenar-Pausa {
    try {
        if ($Sync.Datos -is [hashtable] -and $Sync.Datos.Viejo) {
            $aPausa.Lista.Tag.Vacio = 'Tu celular no tiene la pausa de apps sin uso. Existe desde Android 11.'
            Lista-Poner $aPausa.Lista @()
            return
        }
        $items = @(); $si = 0
        foreach ($a in @($Sync.Datos)) {
            if ($null -eq $a) { continue }
            if ($a['S']) { $e = 'Activada'; $c = $cVerde; $g = 'si'; $si++ } else { $e = 'Desactivada'; $c = $cTexto2; $g = 'no' }
            $items += , @{ T = (Nombre-Lindo $a['P']); E = $e; C = $c; G = $g; M = $false; D = @{ P = $a['P']; N = '' } }
        }
        Nombres-Unicos $items
        Lista-Poner $aPausa.Lista $items
        Segmentos-Textos $aPausa.Filtro @{ '' = ('Todas (' + $items.Count + ')'); 'si' = ('Activadas (' + $si + ')'); 'no' = ('Desactivadas (' + ($items.Count - $si) + ')') }
    } catch { Log-Pantalla ('Error al mostrar la lista: ' + $_.Exception.Message) }
}

function Llenar-Fondo {
    try {
        $items = @(); $r = 0; $boot = 0
        foreach ($a in @($Sync.Datos)) {
            if ($null -eq $a) { continue }
            if ($a['R']) { $e = 'Restringida'; $c = $cAmarillo; $g = 'restr'; $r++ } else { $e = 'Libre'; $c = $cVerde; $g = 'libre' }
            $g2 = $null
            if ($a['A']) { $g2 = 'boot'; $boot++ }
            $items += , @{ T = (Nombre-Lindo $a['P']); E = $e; C = $c; G = $g; G2 = $g2; M = $false; D = @{ P = $a['P']; N = '' } }
        }
        Nombres-Unicos $items
        foreach ($it in $items) {
            if ($it.G2 -eq 'boot') { $it.T += '   ·   arranca sola al prender' }
            if ($it.D.P -match 'whatsapp|telegram|orca|signal|messenger|mail') { $it.T += '   ·   mejor dejarla libre' }
        }
        Lista-Poner $aFondo.Lista $items
        Segmentos-Textos $aFondo.Filtro @{ '' = ('Todas (' + $items.Count + ')'); 'libre' = ('Libres (' + ($items.Count - $r) + ')'); 'restr' = ('Restringidas (' + $r + ')'); 'boot' = ('Arrancan solas (' + $boot + ')') }
    } catch { Log-Pantalla ('Error al mostrar la lista: ' + $_.Exception.Message) }
}

function Llenar-Fabrica {
    try {
        $items = @(); $ap = 0
        foreach ($a in @($Sync.Datos)) {
            if ($null -eq $a) { continue }
            if ($a['E'] -eq 'Apagada') { $e = 'Apagada'; $c = $cVerde; $g = 'apag'; $ap++ } else { $e = 'Activa'; $c = $cTexto2; $g = 'act' }
            $items += , @{ T = [string]$a['N']; E = $e; C = $c; G = $g; M = $false; D = @{ P = $a['P']; N = [string]$a['N'] } }
        }
        Lista-Poner $aFab.Lista $items
        Segmentos-Textos $aFab.Filtro @{ '' = ('Todas (' + $items.Count + ')'); 'act' = ('Activas (' + ($items.Count - $ap) + ')'); 'apag' = ('Apagadas (' + $ap + ')') }
        if ($items.Count -eq 0) { $aFab.Lista.Tag.Vacio = 'No hay apps de fábrica de la lista segura en este celular. ¡Está bastante limpio!'; $aFab.Lista.Invalidate() }
    } catch { Log-Pantalla ('Error al mostrar la lista: ' + $_.Exception.Message) }
}

function Cargar-MisApps { $null = Iniciar-Tarea $tBuscarMisApps $null { Llenar-MisApps } }
function Cargar-Pausa { $null = Iniciar-Tarea $tBuscarPausa $null { Llenar-Pausa } }
function Cargar-Fondo { $null = Iniciar-Tarea $tBuscarFondo $null { Llenar-Fondo } }
function Cargar-Fabrica { $null = Iniciar-Tarea $tBuscarApps $AppsFabrica { Llenar-Fabrica } }

# Al entrar a una pestaña de apps por primera vez, la lista se carga sola
function Auto-CargarApps([string]$n) {
    if ($Sync.Ocupado -or -not $script:Modelo) { return }
    switch ($n) {
        'Mis apps' { if ($aMis.Lista.Tag.Items.Count -eq 0) { Cargar-MisApps } }
        'Pausa' { if ($aPausa.Lista.Tag.Items.Count -eq 0) { Cargar-Pausa } }
        'Segundo plano' { if ($aFondo.Lista.Tag.Items.Count -eq 0) { Cargar-Fondo } }
        'De fábrica' { if ($aFab.Lista.Tag.Items.Count -eq 0) { Cargar-Fabrica } }
        'Juegos' { if ($aJuegos.Lista.Tag.Items.Count -eq 0) { Cargar-Juegos } }
        'Qué está abierto' { Cargar-Tareas }
        'Concentración' { if ($aConc.Lista.Tag.Items.Count -eq 0) { Cargar-Conc } }
        'Actualizaciones' { if ($aAct.Lista.Tag.Items.Count -eq 0) { Cargar-Act } }
        'Liberar espacio' { if ($aCache.Lista.Tag.Items.Count -eq 0) { Cargar-Cache } }
        'Apps que lo despiertan' { if ($aWake.Lista.Tag.Items.Count -eq 0) { Cargar-Wake } }
    }
}
$pestApps.AlCambiar = { param($n) Auto-CargarApps $n }
$pestVel.AlCambiar = { param($n) Auto-CargarApps $n }
$pestBat.AlCambiar = { param($n) Auto-CargarApps $n }
$pestEsp.AlCambiar = { param($n) Auto-CargarApps $n }
$pestProd.AlCambiar = { param($n) Auto-CargarApps $n }

function Instalar-Apks($rutas) {
    $ok = @($rutas | Where-Object { $_ -match '(?i)\.apk$' -and (Test-Path -LiteralPath $_) })
    if ($ok.Count -eq 0) { Mostrar-Aviso 'Eso no es un archivo de app. Tiene que terminar en .apk'; return }
    $null = Iniciar-Tarea $tInstalar $ok { Cargar-MisApps }
}

function Pasar-Archivos($rutas) {
    $r = @($rutas | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
    if ($r.Count -eq 0) { return }
    $null = Iniciar-Tarea $tPasar @{ Rutas = $r; Dest = $segDest.Valor }
}

function Carpeta-De([string]$nombre) { return [System.IO.Path]::Combine($script:Destino, $nombre) }

# ==========================================================
#   Botones
# ==========================================================
$btnActualizar.Add_Click({ Iniciar-Refresco })

$btnCopiar.Add_Click({
    $txt = ($txtLog.Tag.Items | ForEach-Object { $_.T }) -join "`r`n"
    if ($txt) { [System.Windows.Forms.Clipboard]::SetText($txt); $btnCopiar.Text = '¡Copiado!' }
})

function Pedir-CarpetaAdb {
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Elegí la carpeta "platform-tools" (la que tiene adb.exe)'
    $ok = $false
    if ($dlg.ShowDialog($form) -eq 'OK') {
        if (Test-Path -LiteralPath (Join-Path $dlg.SelectedPath 'adb.exe')) { Poner-CarpetaAdb $dlg.SelectedPath; $ok = $true }
        else { Mostrar-Aviso 'En esa carpeta no está adb.exe. Elegí la carpeta "platform-tools".' }
    }
    $dlg.Dispose()
    return $ok
}
$btnReconectar.Add_Click({
    if (-not (Test-Path -LiteralPath $AdbPath)) { if (-not (Pedir-CarpetaAdb)) { return } }
    if ($Sync.Ocupado) { Mostrar-Aviso 'Esperá a que termine lo que se está haciendo ahora.'; return }
    if ($script:ModoWifi) {
        $null = Ejecutar ('connect ' + $env:ANDROID_SERIAL)
    } else {
        Remove-Item Env:ANDROID_SERIAL -ErrorAction SilentlyContinue
        $script:Modelo = $null
        $null = Ejecutar 'kill-server'
        $null = Ejecutar 'start-server'
    }
    if (Revisar-Conexion) { Iniciar-Refresco }
})

$btnReiniciar.Add_Click({
    Mostrar-Confirmacion ('¿Reiniciar el celular ahora?' + "`n`n" + 'Es lo mejor después de optimizar: arranca limpio y más rápido. Tarda alrededor de un minuto.') 'Sí, reiniciar' {
        $null = Iniciar-Tarea $tReiniciar
    }
})

$btnVolver.Add_Click({
    Mostrar-Confirmacion ('¿Volver todo como estaba?' + "`n`n" + 'Deshace los cambios de animaciones, pantalla, modo oscuro (también el forzado), tiempo de pantalla, desenfoque, búsquedas de fondo, apps restringidas, pausa de apps, apps que despiertan el celular, DNS, modo concentración y modo juego. Las apps de fábrica se activan desde Apps > De fábrica.') 'Sí, volver' {
        $null = Iniciar-Tarea $tRestaurarTodo
    }
})

# --- Espacio ---
$btnCarpeta.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Elegí dónde guardar los archivos del celular'
    if ($dlg.ShowDialog($form) -eq 'OK') {
        $script:Destino = $dlg.SelectedPath
        $lblDestino.Text = $script:Destino
    }
})

$btnMover.Add_Click({
    $sel = Lista-Marcadas $listaCats
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá al menos una cosa para mover.'; return }
    $null = Iniciar-Tarea $tCalcular @{ Cats = $sel } {
        $d = $Sync.Datos
        if (-not $d -or $d.Cant -eq 0) { Mostrar-Aviso 'No se encontraron archivos para mover en lo que marcaste.'; return }
        $script:PlanMover = $d
        $txt = 'Se van a mover ' + $d.Cant + ' archivos (' + (Tamano $d.Total) + ') a:' + "`n" + $script:Destino + "`n`n" +
               'Primero se copian y se revisa cada uno. Solo se borran del celular los que llegaron completos a la PC.'
        Mostrar-Confirmacion $txt 'Sí, mover' {
            $null = Iniciar-Tarea $tMover @{ Plan = $script:PlanMover.Plan; Total = $script:PlanMover.Total; Dest = $script:Destino }
        }
    }
})

function Elegir-Archivos {
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Elegí los archivos para pasar al celular'
    $dlg.Multiselect = $true
    if ($dlg.ShowDialog($form) -eq 'OK') { Pasar-Archivos $dlg.FileNames }
}
$zona.Add_Click({ Elegir-Archivos })
$btnElegirArch.Add_Click({ Elegir-Archivos })
$btnElegirCarp.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Elegí la carpeta para pasar al celular'
    if ($dlg.ShowDialog($form) -eq 'OK') { Pasar-Archivos @($dlg.SelectedPath) }
})
$zona.Add_DragDrop({
    param($s, $e)
    $s.Tag.Encima = $false; $s.Invalidate()
    Pasar-Archivos ([string[]]$e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop))
})

# --- Apps: Mis apps ---
$aMis.Actualizar.Add_Click({ Cargar-MisApps })
$aMis.Si.Add_Click({
    $sel = Lista-Marcadas $aMis.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista las apps que quieras desinstalar.'; return }
    $script:SelMis = $sel
    $txt = 'Se van a desinstalar ' + $sel.Count + ' apps.' + "`n`n" + 'Se borran junto con todo lo que tengan guardado adentro (sesiones, partidas, chats). Esto no se puede deshacer.'
    $imp = @($sel | Where-Object { $_.P -match 'whatsapp|telegram|bank|banco|mercadopago|brubank|uala|galicia|santander|bbva|naranja|authenticator' })
    if ($imp.Count -gt 0) { $txt += "`n`n" + 'OJO: marcaste ' + (($imp | ForEach-Object { $_.N }) -join ', ') + '. Revisá que tengas copia o que puedas volver a entrar.' }
    Mostrar-Confirmacion $txt 'Sí, desinstalar' {
        $null = Iniciar-Tarea $tDesinstalar $script:SelMis { Cargar-MisApps }
    }
})
$aMis.No.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Elegí la app para instalar'
    $dlg.Filter = 'Apps de Android (*.apk)|*.apk'
    $dlg.Multiselect = $true
    if ($dlg.ShowDialog($form) -eq 'OK') { Instalar-Apks $dlg.FileNames }
})
$aMis.Lista.Add_DragEnter({
    param($s, $e)
    if ($e.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { $e.Effect = 'Copy' }
})
$aMis.Lista.Add_DragDrop({
    param($s, $e)
    Instalar-Apks ([string[]]$e.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop))
})

# --- Apps: Pausa ---
$aPausa.Actualizar.Add_Click({ Cargar-Pausa })
$aPausa.Si.Add_Click({
    $sel = Lista-Marcadas $aPausa.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista las apps a las que quieras activarles la pausa.'; return }
    $null = Iniciar-Tarea $tPausa @{ Apps = $sel; Modo = 'allow' } { Cargar-Pausa }
})
$aPausa.No.Add_Click({
    $sel = Lista-Marcadas $aPausa.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista las apps a las que quieras desactivarles la pausa.'; return }
    $null = Iniciar-Tarea $tPausa @{ Apps = $sel; Modo = 'ignore' } { Cargar-Pausa }
})

# --- Apps: Segundo plano ---
$aFondo.Actualizar.Add_Click({ Cargar-Fondo })
$aFondo.Si.Add_Click({
    $sel = Lista-Marcadas $aFondo.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista las apps que quieras restringir.'; return }
    $null = Iniciar-Tarea $tRestringir $sel { Cargar-Fondo }
})
$aFondo.No.Add_Click({
    $sel = Lista-Marcadas $aFondo.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista las apps que quieras dejar libres.'; return }
    $null = Iniciar-Tarea $tLiberar $sel { Cargar-Fondo }
})

# --- Apps: De fábrica ---
$aFab.Actualizar.Add_Click({ Cargar-Fabrica })
$aFab.Si.Add_Click({
    $sel = Lista-Marcadas $aFab.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista las apps de fábrica que quieras apagar.'; return }
    $script:SelFabrica = $sel
    Mostrar-Confirmacion ('Se van a apagar ' + $sel.Count + ' apps de fábrica.' + "`n`n" + 'Dejan de funcionar y de gastar memoria y batería. Las podés volver a activar cuando quieras.') 'Sí, apagar' {
        $null = Iniciar-Tarea $tApagarApps $script:SelFabrica { Cargar-Fabrica }
    }
})
$aFab.No.Add_Click({
    $sel = Lista-Marcadas $aFab.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista las apps que quieras volver a activar.'; return }
    $null = Iniciar-Tarea $tActivarApps $sel { Cargar-Fabrica }
})

# --- Herramientas ---
$btnCaptura.Add_Click({ $null = Iniciar-Tarea $tCaptura (Carpeta-De 'Capturas') })

$script:Grabando = $false
$btnGrabar.Add_Click({
    if ($script:Grabando) {
        $null = Ejecutar 'shell pkill -INT screenrecord; killall -INT screenrecord'
        $btnGrabar.Text = 'Guardando...'
        return
    }
    $ok = Iniciar-Tarea $tGrabar (Carpeta-De 'Grabaciones') {
        $script:Grabando = $false
        $btnGrabar.Text = 'Grabar pantalla'
        Estilo-Boton $btnGrabar $false
    }
    if ($ok) {
        $script:Grabando = $true
        $btnGrabar.Text = 'Detener grabación'
        Estilo-Boton $btnGrabar $false $cRojo
    }
})

$btnEspejo.Add_Click({
    $exe = Get-ChildItem -LiteralPath $Base -Filter 'scrcpy.exe' -Recurse -Depth 2 -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $exe) {
        Mostrar-Confirmacion ('Para esto hace falta un programa gratis llamado scrcpy.' + "`n`n" + '1. Tocá "Abrir descarga".' + "`n" + '2. Bajá el archivo que dice "win64" y termina en .zip' + "`n" + '3. Descomprimilo dentro de la carpeta platform-tools.' + "`n" + '4. Volvé a tocar "Ver el celular en la PC".') 'Abrir descarga' {
            Start-Process 'https://github.com/Genymobile/scrcpy/releases/latest'
        }
        return
    }
    if (-not (Revisar-Conexion)) { Mostrar-Aviso 'Conectá el celular primero.'; return }
    $env:ADB = $AdbPath
    $argumentos = '--window-title "Mi celular" --stay-awake'
    if ($env:ANDROID_SERIAL) { $argumentos += ' --serial=' + $env:ANDROID_SERIAL }
    Start-Process -FilePath $exe.FullName -WorkingDirectory $exe.DirectoryName -ArgumentList $argumentos
    Log 'Abriendo la pantalla del celular en la PC. Para cerrarla, cerrá esa ventana.'
})

$btnWifi.Add_Click({
    if ($script:ModoWifi) {
        if ($Sync.Ocupado) { Mostrar-Aviso 'Esperá a que termine lo que se está haciendo ahora.'; return }
        $null = Ejecutar ('disconnect ' + $env:ANDROID_SERIAL)
        Remove-Item Env:ANDROID_SERIAL -ErrorAction SilentlyContinue
        $script:ModoWifi = $false
        $script:Modelo = $null
        $btnWifi.Text = 'Conectar sin cable'
        $null = Revisar-Conexion
        Mostrar-Aviso 'Listo, volviste al cable. Conectá el celular por USB.'
        return
    }
    $Sync.Wifi = $null
    $null = Iniciar-Tarea $tWifi $null {
        if ($Sync.Wifi) {
            $env:ANDROID_SERIAL = $Sync.Wifi
            $script:ModoWifi = $true
            $script:Modelo = $null
            $btnWifi.Text = 'Volver al cable'
            $null = Revisar-Conexion
            Mostrar-Aviso ('¡Listo! Ya podés desconectar el cable.' + "`n`n" + 'El celular y la PC tienen que estar en el mismo WiFi. Si reiniciás el celular, hay que conectarlo con el cable y volver a tocar "Conectar sin cable".')
        }
    }
})

$btnMemExtra.Add_Click({
    $null = Iniciar-Tarea $tMemExtra $null {
        $x = $Sync.Datos
        if (-not $x -or $x.Extra -eq 0) { return }
        $txt = 'Tu celular usa parte del almacenamiento como memoria extra (en Motorola se llama "RAM Boost").' + "`n`n" +
               'Apagarla hace que el celular responda más rápido y con menos trabones. A cambio, las apps de atrás se cierran un poco más seguido.' + "`n`n" +
               'Motorola no deja apagarla desde la PC, solo desde el celular:' + "`n" +
               '1. Tocá "Abrir Ajustes" y se abren en el celular.' + "`n" +
               '2. Tocá la lupa y buscá "RAM Boost" (o "Memoria").' + "`n" +
               '3. Apagalo.' + "`n" +
               '4. Reiniciá el celular para que haga efecto.'
        Mostrar-Confirmacion $txt 'Abrir Ajustes' {
            $null = Ejecutar 'shell am start -a android.settings.SETTINGS'
        }
    }
})

$btnInforme.Add_Click({ $null = Iniciar-Tarea $tInforme (Carpeta-De 'Informes') })

# ==========================================================
#   Historial y optimización semanal (se guarda en la PC)
# ==========================================================
$RutaDatos = [System.IO.Path]::Combine([Environment]::GetFolderPath('ApplicationData'), 'OptimizadorCelular', 'datos.json')
$script:Datos = @{ Auto = $true; Ultima = @{}; Historial = (New-Object System.Collections.ArrayList); NextId = ''; Tema = 'Violeta'; NextDnsHost = '52a4d6.dns.nextdns.io'; NextDnsOn = $false }

function Cargar-Datos {
    if (-not (Test-Path -LiteralPath $RutaDatos)) { return }
    try {
        $j = [System.IO.File]::ReadAllText($RutaDatos, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($null -ne $j.Auto) { $script:Datos.Auto = [bool]$j.Auto }
        if ($j.NextId) { $script:Datos.NextId = [string]$j.NextId }
        if ($j.NextDnsHost) { $script:Datos.NextDnsHost = [string]$j.NextDnsHost }
        if ($null -ne $j.NextDnsOn) { $script:Datos.NextDnsOn = [bool]$j.NextDnsOn }
        if ($j.Tema) { $script:Datos.Tema = [string]$j.Tema }
        if ($j.Ultima) { foreach ($p in $j.Ultima.PSObject.Properties) { $script:Datos.Ultima[$p.Name] = [string]$p.Value } }
        foreach ($h in @($j.Historial)) {
            if ($null -eq $h) { continue }
            [void]$script:Datos.Historial.Add([ordered]@{ Fecha = [string]$h.Fecha; Modelo = [string]$h.Modelo; Tipo = [string]$h.Tipo; Espacio = [double]$h.Espacio; Memoria = [double]$h.Memoria })
        }
    } catch {
        # Si el archivo está dañado, se guarda una copia aparte para no perder nada
        try { Copy-Item -LiteralPath $RutaDatos -Destination ($RutaDatos + '.danado-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force } catch {}
        Log 'Ojo: no se pudo leer el historial. Se guardó una copia aparte para no perderlo.'
    }
}

function Guardar-Datos {
    try {
        $dir = [System.IO.Path]::GetDirectoryName($RutaDatos)
        $null = New-Item -ItemType Directory -Path $dir -Force
        $obj = [ordered]@{ Auto = $script:Datos.Auto; NextId = $script:Datos.NextId; Tema = $script:Datos.Tema; NextDnsHost = $script:Datos.NextDnsHost; NextDnsOn = $script:Datos.NextDnsOn; Ultima = $script:Datos.Ultima; Historial = @($script:Datos.Historial) }
        $json = ConvertTo-Json -InputObject $obj -Depth 5
        $tmp = $RutaDatos + '.tmp'
        [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $RutaDatos) { Copy-Item -LiteralPath $RutaDatos -Destination ($RutaDatos + '.bak') -Force }
        Move-Item -LiteralPath $tmp -Destination $RutaDatos -Force
    } catch { Log ('Ojo: no se pudo guardar el historial: ' + $_.Exception.Message) }
}

function Leer-Fecha([string]$s) {
    try { return [DateTime]::Parse($s, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime() } catch { return $null }
}

function Registrar-Historial {
    $d = $Sync.Datos
    if (-not ($d -is [hashtable]) -or -not $d.Tipo) { return }
    [double]$esp = 0; [double]$mem = 0
    if ($d.ContainsKey('Liberado')) { $esp = [double]$d.Liberado }
    elseif ($d.Antes -and $d.Despues) {
        if ([string]$d.Antes.ESPK -match '^\d+$' -and [string]$d.Despues.ESPK -match '^\d+$') { $esp = ([double]$d.Despues.ESPK - [double]$d.Antes.ESPK) * 1KB }
        if ([string]$d.Antes.MEM -match '^\d+$' -and [string]$d.Despues.MEM -match '^\d+$') { $mem = ([double]$d.Despues.MEM - [double]$d.Antes.MEM) * 1MB }
    }
    $modelo = [string]$script:Modelo
    [void]$script:Datos.Historial.Add([ordered]@{ Fecha = (Get-Date).ToString('o'); Modelo = $modelo; Tipo = [string]$d.Tipo; Espacio = $esp; Memoria = $mem })
    if ($d.Tipo -eq 'Optimización completa' -and $modelo) { $script:Datos.Ultima[$modelo] = (Get-Date).ToString('o') }
    Guardar-Datos
    Llenar-Historial
}

function Llenar-Historial {
    $items = @()
    [double]$total = 0
    $completas = 0
    $ultima = $null
    for ($i = $script:Datos.Historial.Count - 1; $i -ge 0; $i--) {
        $h = $script:Datos.Historial[$i]
        $f = Leer-Fecha $h.Fecha
        $fecha = ''
        if ($f) { $fecha = $f.ToString('dd/MM/yyyy HH:mm') }
        if ($h.Tipo -eq 'Optimización completa') { $completas++; if (-not $ultima) { $ultima = $fecha } }
        $txt = $fecha + '   ·   ' + $h.Tipo
        if ($h.Modelo) { $txt += '   ·   ' + $h.Modelo }
        $e = ''; $c = $cTexto2
        if ($h.Espacio -ge 1MB) { $e = '+' + (Tamano $h.Espacio) + ' libres'; $c = $cVerde; $total += $h.Espacio }
        elseif ($h.Memoria -ge 1MB) { $e = '+' + (Tamano $h.Memoria) + ' memoria'; $c = $cAcentoSuave }
        $items += , @{ T = $txt; E = $e; C = $c }
    }
    Lista-Poner $listaHist $items
    if ($items.Count -eq 0) { $lblTotales.Text = 'Todavía no hay nada guardado.' }
    else {
        $t = 'En total liberaste ' + (Tamano $total) + ' de espacio.'
        if ($completas -gt 0) { $t += "`n" + $completas + ' optimizaciones completas  ·  la última: ' + $ultima }
        $lblTotales.Text = $t
    }
}

$script:AutoHecho = $false
function Revisar-Auto {
    if (-not $script:Datos.Auto -or $script:AutoHecho -or $Sync.Ocupado -or $capa.Visible -or -not $script:Modelo) { return }
    $k = $script:Modelo
    if (-not $script:Datos.Ultima.ContainsKey($k)) {
        # Primera vez que se ve este celular: se empieza a contar la semana desde hoy
        $script:Datos.Ultima[$k] = (Get-Date).ToString('o'); Guardar-Datos; return
    }
    $f = Leer-Fecha $script:Datos.Ultima[$k]
    if (-not $f -or ((Get-Date) - $f).TotalDays -lt 7) { return }
    $script:AutoHecho = $true
    if (Iniciar-Tarea $tCompleta) {
        Log 'Pasó más de una semana desde la última optimización: empezó la optimización automática.'
        Mostrar-Aviso ('Pasó más de una semana desde la última optimización, así que empezó sola.' + "`n`n" + 'No desconectes el cable hasta que termine. Si no querés que pase, apagalo en Resumen > "Optimizar solo cada semana".')
    }
}

# ==========================================================
#   Juegos y apps que despiertan el celular
# ==========================================================
function Llenar-Juegos {
    try {
        if ($Sync.Datos -is [hashtable] -and $Sync.Datos.Viejo) {
            $aJuegos.Lista.Tag.Vacio = 'Tu celular no tiene modos por juego. Existe desde Android 12, y algunas marcas no lo dejan usar.'
            Lista-Poner $aJuegos.Lista @(); return
        }
        $items = @(); $perf = 0
        foreach ($a in @($Sync.Datos)) {
            if ($null -eq $a) { continue }
            switch ($a['Modo']) {
                'performance' { $e = 'Rendimiento'; $c = $cVerde; $g = 'perf'; $perf++ }
                'battery' { $e = 'Ahorro'; $c = $cAmarillo; $g = 'normal' }
                default { $e = 'Normal'; $c = $cTexto2; $g = 'normal' }
            }
            $items += , @{ T = (Nombre-Lindo $a['P']); E = $e; C = $c; G = $g; M = $false; D = @{ P = $a['P']; N = '' } }
        }
        Nombres-Unicos $items
        if ($items.Count -eq 0) { $aJuegos.Lista.Tag.Vacio = 'No se encontraron juegos en tu celular.' }
        Lista-Poner $aJuegos.Lista $items
        Segmentos-Textos $aJuegos.Filtro @{ '' = ('Todos (' + $items.Count + ')'); 'perf' = ('Rendimiento (' + $perf + ')'); 'normal' = ('Normal (' + ($items.Count - $perf) + ')') }
    } catch { Log-Pantalla ('Error al mostrar la lista: ' + $_.Exception.Message) }
}

function Hace-Cuanto([int]$seg) {
    if ($seg -lt 60) { return 'hace segundos' }
    if ($seg -lt 3600) { return 'hace ' + [int]($seg / 60) + ' min' }
    if ($seg -lt 86400) { return 'hace ' + [int]($seg / 3600) + ' h' }
    return 'hace ' + [int]($seg / 86400) + ' días'
}

function Llenar-Wake {
    try {
        $items = @(); $bl = 0
        foreach ($a in @($Sync.Datos)) {
            if ($null -eq $a) { continue }
            if ($a['B']) { $e = 'Bloqueada'; $c = $cAmarillo; $g = 'bloq'; $bl++ } else { $e = 'Permitida'; $c = $cVerde; $g = 'perm' }
            $items += , @{ T = (Nombre-Lindo $a['P']); E = $e; C = $c; G = $g; M = $false; D = @{ P = $a['P']; N = '' }; S = [int]$a['Seg'] }
        }
        Nombres-Unicos $items
        foreach ($it in $items) {
            if ($it.S -ge 0) { $it.T += '   ·   lo despertó ' + (Hace-Cuanto $it.S) }
            if ($it.D.P -match 'whatsapp|telegram|orca|signal|messenger|mail|clock|alarm|spotify|music|deezer') { $it.T += '   ·   mejor no bloquear' }
        }
        Lista-Poner $aWake.Lista $items
        Segmentos-Textos $aWake.Filtro @{ '' = ('Todas (' + $items.Count + ')'); 'perm' = ('Permitidas (' + ($items.Count - $bl) + ')'); 'bloq' = ('Bloqueadas (' + $bl + ')') }
    } catch { Log-Pantalla ('Error al mostrar la lista: ' + $_.Exception.Message) }
}

function Cargar-Juegos { $null = Iniciar-Tarea $tBuscarJuegos $null { Llenar-Juegos } }
function Cargar-Wake { $null = Iniciar-Tarea $tBuscarWake $null { Llenar-Wake } }

$aJuegos.Actualizar.Add_Click({ Cargar-Juegos })
$aJuegos.Si.Add_Click({
    $sel = Lista-Marcadas $aJuegos.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista los juegos que quieras poner en modo rendimiento.'; return }
    $null = Iniciar-Tarea $tModoJuego @{ Apps = $sel; Modo = 'performance' } { Cargar-Juegos }
})
$aJuegos.No.Add_Click({
    $sel = Lista-Marcadas $aJuegos.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista los juegos que quieras volver a modo normal.'; return }
    $null = Iniciar-Tarea $tModoJuego @{ Apps = $sel; Modo = 'standard' } { Cargar-Juegos }
})

$aWake.Actualizar.Add_Click({ Cargar-Wake })
$aWake.Si.Add_Click({
    $sel = Lista-Marcadas $aWake.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista las apps que no querés que despierten el celular.'; return }
    $script:SelWake = $sel
    Mostrar-Confirmacion ('Se va a bloquear que ' + $sel.Count + ' apps despierten el celular.' + "`n`n" + 'Ahorra batería, pero sus avisos pueden llegar más tarde. Se deshace con "Permitir marcadas" o con Resumen > "Volver todo como estaba".') 'Sí, bloquear' {
        $null = Iniciar-Tarea $tWake @{ Apps = $script:SelWake; Modo = 'ignore' } { Cargar-Wake }
    }
})
$aWake.No.Add_Click({
    $sel = Lista-Marcadas $aWake.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista las apps que quieras volver a permitir.'; return }
    $null = Iniciar-Tarea $tWake @{ Apps = $sel; Modo = 'allow' } { Cargar-Wake }
})

# ==========================================================
#   Guías que abren el lugar justo en el celular
# ==========================================================
$btnLimite.Add_Click({
    if (-not (Revisar-Conexion)) { Mostrar-Aviso 'Conectá el celular primero.'; return }
    $txt = 'Si ponés un límite de 3 y abrís una cuarta app, se abre normal y el celular cierra sola la que hace más tiempo que no usás. Si volvés a esa, arranca de cero.' + "`n`n" +
           'Android no deja cambiarlo desde la PC, así que se hace en el celular:' + "`n" +
           '1. Tocá "Abrir en el celular".' + "`n" +
           '2. Bajá casi hasta el final, hasta "Límite de procesos en segundo plano".' + "`n" +
           '3. Elegí "Como máximo 3 procesos".' + "`n`n" +
           'Vuelve a la normalidad solo cuando reiniciás el celular.'
    Mostrar-Confirmacion $txt 'Abrir en el celular' { $null = Ejecutar 'shell am start -a android.settings.APPLICATION_DEVELOPMENT_SETTINGS' }
})

$btnProteger.Add_Click({
    if (-not (Revisar-Conexion)) { Mostrar-Aviso 'Conectá el celular primero.'; return }
    $txt = 'Hace que el celular deje de cargar antes del 100% (por ejemplo al 80%). Así la batería se gasta menos con los años.' + "`n`n" +
           'No todos los celulares lo tienen, y Android no deja activarlo desde la PC:' + "`n" +
           '1. Tocá "Abrir en el celular".' + "`n" +
           '2. Tocá la lupa de Ajustes y buscá "Carga optimizada" o "Protección de batería".' + "`n" +
           '3. Activalo.'
    Mostrar-Confirmacion $txt 'Abrir en el celular' { $null = Ejecutar 'shell am start -a android.settings.SETTINGS' }
})

# ==========================================================
#   No molestar, escribir y links
# ==========================================================
$script:ZenOn = $false


$btnEscribir.Add_Click({
    if (-not $txtEnviar.Text.Trim()) { Mostrar-Aviso 'Primero escribí algo en el recuadro.'; return }
    $null = Iniciar-Tarea $tTexto @{ Texto = $txtEnviar.Text; Enter = ($segEnter.Valor -eq 'si') }
})

$btnLink.Add_Click({
    $u = $txtEnviar.Text.Trim()
    if (-not $u -or $u -match '\s' -or $u -notmatch '\.') { Mostrar-Aviso 'Eso no parece un link. Pegá en el recuadro algo como: www.google.com'; return }
    $null = Iniciar-Tarea $tLink $u
})

# ==========================================================
#   Notificaciones del celular en la PC
# ==========================================================
$icono = New-Object System.Windows.Forms.NotifyIcon
$icono.Icon = [System.Drawing.SystemIcons]::Information
$icono.Text = 'Optimizador de Celular'
$icono.Visible = $false
$icono.Add_BalloonTipClicked({ $form.Activate() })

$script:NotifActivas = $false
$script:NotifVistas = @{}
$script:PrimeraNotif = $true
$script:SondeoNotif = $null

function Notificaciones-Activar([bool]$on) {
    $script:NotifActivas = $on
    $icono.Visible = $on
    if ($on) {
        $script:PrimeraNotif = $true
        $listaNotif.Tag.Vacio = 'Esperando notificaciones del celular...'
        $listaNotif.Invalidate()
        Iniciar-SondeoNotif
    } else {
        $listaNotif.Tag.Vacio = 'Tocá "Sí" para empezar a ver las notificaciones del celular.'
        $listaNotif.Invalidate()
    }
}

function Iniciar-SondeoNotif {
    if ($script:SondeoNotif -or -not $script:NotifActivas -or -not $script:Modelo) { return }
    $Sync.Notifs = $null
    $rs = [runspacefactory]::CreateRunspace()
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Sync', $Sync)
    $rs.SessionStateProxy.SetVariable('AdbPath', $AdbPath)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $null = $ps.AddScript($Ayudantes.ToString() + "`n" + $tNotif.ToString())
    $script:SondeoNotif = @{ PS = $ps; RS = $rs; H = $ps.BeginInvoke() }
}

function Procesar-Notifs {
    $lista = $Sync.Notifs
    if (-not $lista) { $script:PrimeraNotif = $false; return }
    $nuevas = @()
    foreach ($n in $lista) {
        if ($n.Pkg -in @('android', 'com.android.systemui', 'com.android.shell')) { continue }
        if (-not $n.Titulo -and -not $n.Texto) { continue }
        $k = $n.Pkg + '|' + $n.Titulo + '|' + $n.Texto
        if ($script:NotifVistas.ContainsKey($k)) { continue }
        $script:NotifVistas[$k] = 1
        $nuevas += , $n
    }
    if ($script:NotifVistas.Count -gt 3000) { $script:NotifVistas = @{} }
    if ($nuevas.Count -gt 0) {
        $hora = Get-Date -Format 'HH:mm'
        foreach ($n in $nuevas) {
            $app = Nombre-Lindo $n.Pkg
            $txt = $n.Titulo
            if ($n.Texto) { if ($txt) { $txt += ':  ' + $n.Texto } else { $txt = $n.Texto } }
            $listaNotif.Tag.Items.Insert(0, @{ T = $txt; E = ($app + '  ·  ' + $hora); C = $cAcentoSuave })
        }
        while ($listaNotif.Tag.Items.Count -gt 300) { $listaNotif.Tag.Items.RemoveAt($listaNotif.Tag.Items.Count - 1) }
        Lista-Recalcular $listaNotif
        if (-not $script:PrimeraNotif) {
            $n = $nuevas[-1]
            $titulo = (Nombre-Lindo $n.Pkg)
            if ($n.Titulo) { $titulo += ': ' + $n.Titulo }
            $cuerpo = [string]$n.Texto
            if (-not $cuerpo) { $cuerpo = 'Notificación nueva' }
            if ($nuevas.Count -gt 1) { $cuerpo += '  (y ' + ($nuevas.Count - 1) + ' más)' }
            $icono.ShowBalloonTip(5000, $titulo, $cuerpo, [System.Windows.Forms.ToolTipIcon]::None)
        }
    }
    $script:PrimeraNotif = $false
}

$btnBorrarNotif.Add_Click({ $listaNotif.Tag.Items.Clear(); Lista-Recalcular $listaNotif })

$btnCompleta.Add_Click({ $null = Iniciar-Tarea $tCompleta })


# ==========================================================
#   Administrador de tareas
# ==========================================================
function Llenar-Tareas {
    try {
        $d = $Sync.Datos
        $items = @(); $apps = 0
        foreach ($a in @($d.Lista)) {
            if ($null -eq $a) { continue }
            $mb = $a['B'] / 1MB
            if ($mb -ge 300) { $c = $cRojo } elseif ($mb -ge 120) { $c = $cAmarillo } else { $c = $cTexto2 }
            if ($a['App']) {
                $nom = Nombre-Lindo $a['P']
                $items += , @{ T = $nom; E = (Tamano $a['B']); C = $c; G = 'app'; M = $false; D = @{ P = $a['P']; N = '' } }
                $apps++
            } else {
                $nom = $a['P']
                if ($nom -match '\.') { $nom = Nombre-Lindo $nom }
                $items += , @{ T = ($nom + '   ·   Sistema'); TC = $cTexto2; E = (Tamano $a['B']); C = $c; G = 'sis'; M = $false; D = @{ P = $a['P']; N = $nom; Sis = $true } }
            }
        }
        $soloApps = @($items | Where-Object { $_.G -eq 'app' })
        Nombres-Unicos $soloApps
        foreach ($it in $items) { if ($it.G -eq 'app' -and $it.D.P -match 'whatsapp|telegram|orca|signal|messenger|mail|clock|alarm') { $it.T += '   ·   te deja de avisar si la cerrás' } }
        Lista-Poner $aTareas.Lista $items
        Segmentos-Textos $aTareas.Filtro @{ '' = ('Todo (' + $items.Count + ')'); 'app' = ('Apps (' + $apps + ')'); 'sis' = ('Sistema (' + ($items.Count - $apps) + ')') }
        if ($d.Total -gt 0) {
            $lblMemUso.Text = 'En uso: ' + (Tamano $d.Usada) + ' de ' + (Tamano $d.Total)
        }
    } catch { Log-Pantalla ('Error al mostrar la lista: ' + $_.Exception.Message) }
}
function Cargar-Tareas { $null = Iniciar-Tarea $tProcesos $null { Llenar-Tareas } }

$aTareas.Actualizar.Add_Click({ Cargar-Tareas })
$aTareas.Si.Add_Click({
    $sel = @(Lista-Marcadas $aTareas.Lista)
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista lo que quieras cerrar.'; return }
    $sis = @($sel | Where-Object { $_.Sis })
    $ok = @($sel | Where-Object { -not $_.Sis })
    if ($ok.Count -eq 0) { Mostrar-Aviso 'Lo que marcaste es parte del sistema de Android: no se puede cerrar. Marcá apps (las que no dicen "Sistema").'; return }
    if ($sis.Count -gt 0) { Log ('Se saltearon ' + $sis.Count + ' cosas del sistema (no se pueden cerrar).') }
    $null = Iniciar-Tarea $tCerrarSel $ok { Cargar-Tareas }
})
$aTareas.No.Add_Click({
    Mostrar-Confirmacion ('¿Cerrar todas las apps abiertas?' + "`n`n" + 'No se cierran WhatsApp, Telegram, alarmas ni el teclado, para que te sigan llegando los mensajes.') 'Sí, cerrar' {
        $null = Iniciar-Tarea $tCerrar $null { Cargar-Tareas }
    }
})


# ==========================================================
#   Temporales por app y actualizaciones
# ==========================================================
function Llenar-Cache {
    try {
        $items = @(); $grandes = 0
        foreach ($a in @($Sync.Datos.Lista)) {
            if ($null -eq $a) { continue }
            $g = 'chica'; $c = $cTexto2
            if ($a['B'] -ge 100MB) { $g = 'grande'; $c = $cAmarillo; $grandes++ }
            if ($a['B'] -ge 500MB) { $c = $cRojo }
            $items += , @{ T = (Nombre-Lindo $a['P']); E = (Tamano $a['B']); C = $c; G = $g; M = $false; D = @{ P = $a['P']; N = '' } }
        }
        Nombres-Unicos $items
        if ($items.Count -eq 0) { $aCache.Lista.Tag.Vacio = 'Ninguna app tiene temporales importantes. ¡Bien!' }
        Lista-Poner $aCache.Lista $items
        Segmentos-Textos $aCache.Filtro @{ '' = ('Todas (' + $items.Count + ')'); 'grande' = ('Más de 100 MB (' + $grandes + ')') }
    } catch { Log-Pantalla ('Error al mostrar la lista: ' + $_.Exception.Message) }
}
function Cargar-Cache { $null = Iniciar-Tarea $tBuscarCache $null { Llenar-Cache } }

$aCache.Actualizar.Add_Click({ Cargar-Cache })
$aCache.Si.Add_Click({
    $sel = Lista-Marcadas $aCache.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista las apps que quieras limpiar.'; return }
    $null = Iniciar-Tarea $tLimpiarCache $sel { Cargar-Cache }
})
$aCache.No.Add_Click({ $null = Iniciar-Tarea $tEspacio $null { Cargar-Cache } })

function Llenar-Act {
    try {
        $items = @(); $viejas = 0
        foreach ($a in @($Sync.Datos)) {
            if ($null -eq $a) { continue }
            $dias = [int]$a['D']
            if ($dias -ge 180) { $g = 'vieja'; $c = $cRojo; $viejas++ } elseif ($dias -ge 60) { $g = 'ok'; $c = $cAmarillo } else { $g = 'ok'; $c = $cVerde }
            if ($dias -le 0) { $e = 'Actualizada hoy' } elseif ($dias -lt 60) { $e = 'Hace ' + $dias + ' días' } elseif ($dias -lt 730) { $e = 'Hace ' + [int]($dias / 30) + ' meses' } else { $e = 'Hace ' + [int]($dias / 365) + ' años' }
            $items += , @{ T = (Nombre-Lindo $a['P']); E = $e; C = $c; G = $g; M = $false; D = @{ P = $a['P']; N = '' } }
        }
        Nombres-Unicos $items
        Lista-Poner $aAct.Lista $items
        Segmentos-Textos $aAct.Filtro @{ '' = ('Todas (' + $items.Count + ')'); 'vieja' = ('Sin actualizar +6 meses (' + $viejas + ')'); 'ok' = ('Al día (' + ($items.Count - $viejas) + ')') }
    } catch { Log-Pantalla ('Error al mostrar la lista: ' + $_.Exception.Message) }
}
function Cargar-Act { $null = Iniciar-Tarea $tBuscarAct $null { Llenar-Act } }

$aAct.Actualizar.Add_Click({ Cargar-Act })
$aAct.Si.Add_Click({
    $sel = Lista-Marcadas $aAct.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista la app que quieras ver en Play Store.'; return }
    if ($sel.Count -gt 1) { Log 'Se abre solo la primera marcada (Play Store muestra una por vez).' }
    $null = Iniciar-Tarea $tAbrirPlay $sel[0].P
})
$aAct.No.Add_Click({ $null = Iniciar-Tarea $tAbrirPlay $null })

# ==========================================================
#   Recordatorios
# ==========================================================
function Mostrar-HoraRec { $lblHora.Text = ('{0:00}:{1:00}' -f $script:RecH, $script:RecM) }
$btnHMenos.Add_Click({ $script:RecH = ($script:RecH + 23) % 24; Segmentos-Marcar $segCuando $null; Mostrar-HoraRec })
$btnHMas.Add_Click({ $script:RecH = ($script:RecH + 1) % 24; Segmentos-Marcar $segCuando $null; Mostrar-HoraRec })
$btnMMenos.Add_Click({ $script:RecM = ([int][Math]::Ceiling($script:RecM / 5) * 5 + 55) % 60; Segmentos-Marcar $segCuando $null; Mostrar-HoraRec })
$btnMMas.Add_Click({ $script:RecM = ([int][Math]::Floor($script:RecM / 5) * 5 + 5) % 60; Segmentos-Marcar $segCuando $null; Mostrar-HoraRec })
Mostrar-HoraRec
$btnRecordar.Add_Click({
    $t = $txtRecordar.Text.Trim()
    if (-not $t) { Mostrar-Aviso 'Escribí qué querés que te recuerde (por ejemplo: "Llamar al médico").'; return }
    $null = Iniciar-Tarea $tRecordatorio @{ Texto = $t; H = $script:RecH; M = $script:RecM } { $txtRecordar.Text = '' }
})
$btnVerAlarmas.Add_Click({ $null = Iniciar-Tarea $tVerAlarmas })

# ==========================================================
#   Modo concentración
# ==========================================================
$script:ConcActiva = $false
$script:ConcFin = $null
$script:ConcApps = @()
$script:ConcRevisada = $false
$RedesSociales = 'instagram|facebook\.katana|facebook\.lite|musically|trill|twitter|snapchat|reddit|youtube|twitch|netflix|pinterest|barcelona|disney|primevideo|avod|kwai|likee|9gag|tumblr|discord|spotify'

function Llenar-Conc {
    try {
        $soc = @(); $otras = @()
        foreach ($p in @($Sync.Datos)) {
            if (-not $p) { continue }
            $esSoc = $p -match $RedesSociales
            $it = @{ T = (Nombre-Lindo $p); G = $(if ($esSoc) { 'social' } else { 'otra' }); M = $esSoc; D = @{ P = $p; N = '' } }
            if ($esSoc) { $it.E = 'Red o video'; $it.C = $cAmarillo; $soc += , $it } else { $otras += , $it }
        }
        $items = @($soc | Sort-Object { $_.T }) + @($otras | Sort-Object { $_.T })
        Nombres-Unicos $items
        Lista-Poner $aConc.Lista $items
        Segmentos-Textos $aConc.Filtro @{ '' = ('Todas (' + $items.Count + ')'); 'social' = ('Redes y videos (' + $soc.Count + ')') }
    } catch { Log-Pantalla ('Error al mostrar la lista: ' + $_.Exception.Message) }
}
function Cargar-Conc { $null = Iniciar-Tarea $tBuscarConc $null { Llenar-Conc } }

function Conc-Terminada {
    $script:ConcActiva = $false
    $script:ConcFin = $null
    $script:ConcApps = @()
    $lblConc.Text = ''
}

$aConc.Actualizar.Add_Click({ Cargar-Conc })
$aConc.Si.Add_Click({
    if ($script:ConcActiva) { Mostrar-Aviso 'Ya hay una concentración activa. Si querés cambiarla, primero tocá "Terminar ahora".'; return }
    $sel = Lista-Marcadas $aConc.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista las apps que quieras bloquear mientras te concentrás.'; return }
    $min = [int]$segDuracion.Valor
    if ($min -gt 0) { $dur = 'durante ' + ($segDuracion.Botones | Where-Object { $_.Tag.V -eq $segDuracion.Valor } | Select-Object -First 1).Text } else { $dur = 'hasta que toques "Terminar ahora"' }
    $script:SelConc = $sel
    $script:MinConc = $min
    Mostrar-Confirmacion ('Se van a bloquear ' + $sel.Count + ' apps ' + $dur + ', y se activa "No molestar".' + "`n`n" + 'Si tocás una app bloqueada, el celular te avisa que está en pausa. Podés cortarla antes con "Terminar ahora".') 'Empezar' {
        $null = Iniciar-Tarea $tConcentrar @{ Apps = $script:SelConc; Minutos = $script:MinConc } {
            if ($Sync.Conc -and $Sync.Conc.Ok) {
                $script:ConcActiva = $true
                $script:ConcApps = $script:SelConc
                if ($script:MinConc -gt 0) { $script:ConcFin = (Get-Date).AddMinutes($script:MinConc) } else { $script:ConcFin = $null }
            }
        }
    }
})
$aConc.No.Add_Click({
    $null = Iniciar-Tarea $tTerminarConc $script:ConcApps { Conc-Terminada }
})

function Actualizar-Conc {
    if (-not $script:ConcActiva) { return }
    if ($script:ConcFin) {
        $resta = ($script:ConcFin - (Get-Date)).TotalSeconds
        if ($resta -le 0) {
            if ($script:Modelo -and -not $Sync.Ocupado) { $null = Iniciar-Tarea $tTerminarConc $script:ConcApps { Conc-Terminada } }
            Conc-Terminada
            return
        }
        $lblConc.Text = 'Concentración activa  ·  faltan ' + (Formato-Reloj $resta)
    } else {
        $lblConc.Text = 'Concentración activa (hasta que la termines)'
    }
}

# Al conectar, ver si quedó una concentración andando en el celular
function Revisar-ConcCelular {
    if ($script:ConcRevisada -or -not $script:Modelo -or $Sync.Ocupado) { return }
    $script:ConcRevisada = $true
    $txt = Ejecutar 'shell cat /data/local/tmp/opt_concentracion.txt 2>/dev/null; echo "AHORA=$(date +%s)"'
    $fin = $null; $ahora = $null; $apps = @()
    foreach ($l in $txt) {
        if ($l -match '^FIN=(\d+)') { $fin = [double]$matches[1] }
        elseif ($l -match '^AHORA=(\d+)') { $ahora = [double]$matches[1] }
        elseif ($l -match '^APP=([\w\.]+)') { $apps += , @{ P = $matches[1]; N = (Nombre-Lindo $matches[1]) } }
    }
    if ($null -eq $fin -or $apps.Count -eq 0) { return }
    $script:ConcApps = $apps
    $script:ConcActiva = $true
    if ($fin -gt 0 -and $ahora) {
        if ($ahora -ge $fin) { $script:ConcFin = (Get-Date).AddSeconds(-1) } else { $script:ConcFin = (Get-Date).AddSeconds($fin - $ahora) }
    } else { $script:ConcFin = $null }
}

# ==========================================================
#   DNS y bloqueo de páginas
# ==========================================================
$btnAbrirNext.Add_Click({ Start-Process 'https://my.nextdns.io/signup' })
$btnActNext.Add_Click({
    $id = $txtNext.Text.Trim().ToLower()
    $h = $null
    if ($id -match '^[a-z0-9]{4,16}$') { $h = $id + '.dns.nextdns.io' }
    elseif ($id -match '^[a-z0-9][a-z0-9\.\-]+\.[a-z]{2,}$') { $h = $id }
    if (-not $h) { Mostrar-Aviso 'Pegá tu ID de NextDNS (algo como abc123). Lo encontrás en la página de NextDNS, en "Setup".'; return }
    $script:Datos.NextId = $id
    Guardar-Datos
    $null = Iniciar-Tarea $tDns $h
})
$btnQuitarNext.Add_Click({ $null = Iniciar-Tarea $tDns '' })


# ==========================================================
#   Cambios activos (todo lo que el programa cambió y sigue prendido)
# ==========================================================
$script:FirmaCambios = $null
function Armar-Cambios($d) {
    $lista = @()
    function Agregar-C($k, $t, $donde) { $script:tmpC += , @{ K = $k; T = $t; W = $donde } }
    $script:tmpC = @()
    if ([string]$d.BLUR -eq '1') { Agregar-C 'blur' 'Desenfoque quitado' 'Velocidad > Pantalla' }
    if ([string]$d.NOCHE -eq 'yes') { Agregar-C 'noche' 'Modo oscuro activado' 'Velocidad > Pantalla' }
    if ($script:Inter['pantalla'].On -eq $true) { Agregar-C 'pantalla' 'Pantalla al máximo' 'Velocidad > Pantalla' }
    if ($script:Inter['busquedas'].On -eq $true) { Agregar-C 'busquedas' 'Búsquedas de fondo apagadas' 'Batería > General' }
    if ([string]$d.JUEGO -eq '1') { Agregar-C 'juego' 'Modo juego activado' 'Velocidad > Juegos' }
    if ([string]$d.FDARK -eq 'true') { Agregar-C 'oscurotodo' 'Modo oscuro forzado en todas las apps' 'Velocidad > Pantalla' }
    if ([string]$d.TOUT0 -match '^\d+$' -and [string]$d.TOUT -ne [string]$d.TOUT0) { Agregar-C 'tiempo' ('Pantalla se apaga a los ' + (Texto-Tiempo ([int]$d.TOUT))) 'Batería > General' }
    if ($d.ANIM -and [string]$d.ANIM -notmatch '^1(\.0)?$') { Agregar-C 'anim' ('Animaciones cambiadas (' + $tarjetas['Animaciones'].Text + ')') 'Velocidad > Rendimiento' }
    if ([string]$d.DNSM -eq 'hostname') { Agregar-C 'dns' ('DNS cambiado: ' + $d.DNSS) 'Herramientas > Internet' }
    if ([string]$d.ZEN -match '^[123]$') { Agregar-C 'dnd' '"No molestar" activado' 'Herramientas > Útiles' }
    if ([int]$d.FONDO -gt 0) { Agregar-C 'fondo' ([string]$d.FONDO + ' apps restringidas en segundo plano') 'Apps > Segundo plano' }
    if ([int]$d.PAUSA -gt 0) { Agregar-C 'pausa' ('Pausa cambiada en ' + $d.PAUSA + ' apps') 'Apps > Pausa' }
    if ([int]$d.WAKE -gt 0) { Agregar-C 'wake' ('Cambios en ' + $d.WAKE + ' apps que despiertan el celular') 'Batería > Apps que lo despiertan' }
    if ([string]$d.CONC -eq '1') { Agregar-C 'conc' 'Modo concentración activo' 'Productividad > Concentración' }
    $firma = ($script:tmpC | ForEach-Object { $_.K + $_.T }) -join '|'
    if ($firma -eq $script:FirmaCambios) { return }
    $script:FirmaCambios = $firma
    $marcadas = @{}
    foreach ($it in $listaCambios.Tag.Items) { if ($it.M) { $marcadas[$it.D.K] = 1 } }
    $items = @()
    foreach ($c in $script:tmpC) {
        $items += , @{ T = ($c.T + '   ·   ' + $c.W); E = 'Activo'; C = $cAcentoSuave; M = $marcadas.ContainsKey($c.K); D = @{ K = $c.K } }
    }
    Lista-Poner $listaCambios $items
    $n = $items.Count
    if ($n -gt 0) { $pestInicio.Botones['Cambios activos'].Text = 'Cambios activos (' + $n + ')' } else { $pestInicio.Botones['Cambios activos'].Text = 'Cambios activos' }
}

$btnDeshacer.Add_Click({
    $sel = Lista-Marcadas $listaCambios
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista lo que quieras deshacer.'; return }
    $claves = @($sel | ForEach-Object { $_.K })
    $script:DeshaceConc = ($claves -contains 'conc')
    $null = Iniciar-Tarea $tDeshacer $claves { if ($script:DeshaceConc) { Conc-Terminada } }
})
$btnVolver2.Add_Click({
    Mostrar-Confirmacion ('¿Volver todo como estaba?' + "`n`n" + 'Se deshacen todos los cambios de la lista. Las apps de fábrica que apagaste se activan desde Apps > De fábrica.') 'Sí, volver' {
        $null = Iniciar-Tarea $tRestaurarTodo $null { Conc-Terminada }
    }
})

# ==========================================================
#   Elegir el color de la app
# ==========================================================
function Aplicar-Tema([string]$nombre) {
    if (-not $Temas.Contains($nombre)) { return }
    $t = $Temas[$nombre]
    $viejoA = $cAcento.ToArgb(); $viejoS = $cAcentoSuave.ToArgb()
    $script:cAcento = Color $t[0]
    $script:cAcento2 = Color $t[1]
    $script:cAcentoSuave = Color $t[2]
    $script:TemaActual = $nombre
    $pila = New-Object System.Collections.Stack
    $pila.Push($form)
    while ($pila.Count -gt 0) {
        $c = $pila.Pop()
        foreach ($h in $c.Controls) {
            if ($h.ForeColor.ToArgb() -eq $viejoS) { $h.ForeColor = $cAcentoSuave }
            if ($h.BackColor.ToArgb() -eq $viejoA) { $h.BackColor = $cAcento }
            $pila.Push($h)
        }
    }
    $form.Invalidate($true)
}

$capaColor = New-Object System.Windows.Forms.Panel
$capaColor.BackColor = $cLogFondo
$capaColor.Visible = $false
$cardColor = New-Object System.Windows.Forms.Panel
$cardColor.Size = New-Object System.Drawing.Size(668, 408)
$cardColor.BackColor = $cPanel
Doble-Buffer $cardColor
$cardColor.Add_Paint({ param($s, $e) Pintar-Tarjeta $s $e.Graphics })
$capaColor.Controls.Add($cardColor)
$cardColor.Controls.Add((New-Texto 'Elegí el color de la app' 24 20 372 28 $fSub $cTexto))
$cardColor.Controls.Add((New-Texto 'Se cambia al instante y queda guardado para la próxima vez.' 24 48 620 22 $fChica $cTexto2))
$muestras = @()
$i = 0
foreach ($nom in $Temas.Keys) {
    $m = New-Object System.Windows.Forms.Panel
    $m.Size = New-Object System.Drawing.Size(116, 100)
    $m.Location = New-Object System.Drawing.Point((24 + ($i % 5) * 124), (82 + [Math]::Floor($i / 5) * 106))
    $m.BackColor = $cPanel
    $m.Cursor = [System.Windows.Forms.Cursors]::Hand
    $m.Tag = $nom
    Doble-Buffer $m
    $m.Add_Paint({
        param($s, $e)
        $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
        $g.Clear($s.Parent.BackColor)
        $col = Color $Temas[$s.Tag][0]
        $x = [int](($s.Width - 56) / 2)
        if ($script:TemaActual -eq $s.Tag) {
            $lapiz = New-Object System.Drawing.Pen($cTexto, 3)
            $g.DrawEllipse($lapiz, ($x - 5), 3, 66, 66)
            $lapiz.Dispose()
        }
        $ruta = Ruta-Redonda $x 8 56 56 28
        Pintar-Metal $g $ruta 8 56 $col 24
        $ruta.Dispose()
        $tc = $cTexto2
        if ($script:TemaActual -eq $s.Tag) { $tc = $cTexto }
        [System.Windows.Forms.TextRenderer]::DrawText($g, $s.Tag, $fNegrita, (New-Object System.Drawing.Rectangle(0, 72, $s.Width, 24)), $tc, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter')
    })
    $m.Add_Click({
        Aplicar-Tema $this.Tag
        $script:Datos.Tema = $this.Tag
        Guardar-Datos
        foreach ($x in $muestras) { $x.Invalidate() }
    })
    $cardColor.Controls.Add($m)
    $muestras += , $m
    $i++
}
$btnListoColor = New-Boton 'Listo' 620 44 $true
$btnListoColor.Location = New-Object System.Drawing.Point(24, 346)

# Opción: abrir siempre en pantalla completa (lo lee la pantalla de inicio al arrancar)
$ArchivoVentana = [System.IO.Path]::Combine([Environment]::GetFolderPath('ApplicationData'), 'OptimizadorPC', 'ventana.txt')
$cardColor.Controls.Add((New-Texto 'Abrir siempre en pantalla completa' 24 298 230 36 $fNegrita $cTexto))
$segVentana = New-Segmentos $cardColor 262 299 @(@{ Texto = 'Sí'; Valor = 'max' }, @{ Texto = 'No'; Valor = 'normal' }) {
    param($v)
    try {
        $dv = Split-Path -Parent $ArchivoVentana
        if (-not (Test-Path -LiteralPath $dv)) { New-Item -ItemType Directory -Path $dv -Force | Out-Null }
        [System.IO.File]::WriteAllText($ArchivoVentana, $v)
    } catch {}
    if ($v -eq 'max') { $form.WindowState = 'Maximized' } else { $form.WindowState = 'Normal' }
} 34
$modoV = 'normal'; try { if ((Test-Path -LiteralPath $ArchivoVentana) -and ([System.IO.File]::ReadAllText($ArchivoVentana).Trim() -eq 'max')) { $modoV = 'max' } } catch {}
Segmentos-Marcar $segVentana $modoV

$cardColor.Controls.Add($btnListoColor)
$form.Controls.Add($capaColor)
$btnListoColor.Add_Click({ $capaColor.Visible = $false })
function Abrir-Apariencia {
    $capaColor.Location = New-Object System.Drawing.Point(0, 0)
    $capaColor.Size = $form.ClientSize
    $cardColor.Left = [int](($capaColor.Width - $cardColor.Width) / 2)
    $cardColor.Top = [int](($capaColor.Height - $cardColor.Height) / 2)
    $capaColor.Visible = $true
    $capaColor.BringToFront()
}
$btnColor.Add_Click({ Abrir-Apariencia })
$form.Add_KeyDown({ param($s, $e) if ($capaColor.Visible -and $e.KeyCode -eq 'Escape') { $capaColor.Visible = $false } })


# --- Reloj: actualiza la pantalla en vivo ---
$reloj = New-Object System.Windows.Forms.Timer
$reloj.Interval = 150
$reloj.Add_Tick({
    $l = $null
    $hubo = $false
    while ($Sync.Cola.TryDequeue([ref]$l)) { Lista-Log $txtLog $l; $hubo = $true }
    if ($hubo) { Lista-AlFinal $txtLog; $btnCopiar.Text = 'Copiar' }
    if ($Sync.Ocupado) { $relleno.BackColor = $cAcento }
    Dibujar-Progreso
    Actualizar-Conc
    if ($script:Tarea -and $script:Tarea.H.IsCompleted) {
        try { $null = $script:Tarea.PS.EndInvoke($script:Tarea.H) } catch { Log-Pantalla ('Error: ' + $_.Exception.Message) }
        foreach ($er in $script:Tarea.PS.Streams.Error) { Log-Pantalla ('Error: ' + $er.ToString()) }
        $script:Tarea.PS.Dispose()
        $script:Tarea.RS.Close()
        $script:Tarea = $null
        $Sync.Ocupado = $false
        $lblTrabajo.Text = ''
        Mostrar-Terminado
        Registrar-Historial
        $siguiente = $script:AlTerminar
        $script:AlTerminar = $null
        if ($siguiente) { $null = & $siguiente }
        # El interruptor que se tocó cambia apenas termina (sin esperar la revisión general)
        $tc = $script:ToggleClic; $script:ToggleClic = $null
        if ($tc -and $script:InicioTarea -ge $tc.T -and ($script:InicioTarea - $tc.T).TotalSeconds -lt 120 -and $Sync.Paso -ne 'Cancelado') { Poner-Interruptor $tc.K $tc.On }
        # Si había una revisión en curso, ya viene con datos viejos: se descarta y se hace otra
        if ($script:Refresco) { $script:RefrescoViejo = $true } else { Iniciar-Refresco }
    }
    if ($script:Refresco -and $script:Refresco.H.IsCompleted) {
        try { $null = $script:Refresco.PS.EndInvoke($script:Refresco.H) } catch {}
        $script:Refresco.PS.Dispose()
        $script:Refresco.RS.Close()
        $script:Refresco = $null
        if ($script:RefrescoViejo) { $script:RefrescoViejo = $false; Iniciar-Refresco } else { Llenar-Estado }
    }
    $mm = $null
    $puso = $false
    while ($Sync.MiniCola.TryDequeue([ref]$mm)) {
        $tt = $script:TilesFotos[$mm.P]
        if ($tt) { try { $by = [IO.File]::ReadAllBytes($mm.F); $ms = New-Object System.IO.MemoryStream(,$by); $tt.Tag.Img = [System.Drawing.Image]::FromStream($ms); $tt.Invalidate() } catch {} }
    }
    if ($script:Mini -and $script:Mini.H.IsCompleted) {
        try { $null = $script:Mini.PS.EndInvoke($script:Mini.H) } catch {}
        $script:Mini.PS.Dispose(); $script:Mini.RS.Close(); $script:Mini = $null
    }
    if ($script:SondeoNotif -and $script:SondeoNotif.H.IsCompleted) {
        try { $null = $script:SondeoNotif.PS.EndInvoke($script:SondeoNotif.H) } catch {}
        $script:SondeoNotif.PS.Dispose()
        $script:SondeoNotif.RS.Close()
        $script:SondeoNotif = $null
        Procesar-Notifs
    }
})

$relojConexion = New-Object System.Windows.Forms.Timer
$relojConexion.Interval = 4000
$script:Vueltas = 0
$relojConexion.Add_Tick({
    if ($Sync.Ocupado) { Iniciar-SondeoNotif; return }
    if (Revisar-Conexion) {
        $script:Vueltas++
        if ($script:Vueltas -ge 5 -or $lblModelo.Text -eq '') { $script:Vueltas = 0; Iniciar-Refresco }
        Revisar-ConcCelular
        Revisar-Auto
    }
    Iniciar-SondeoNotif
})

$form.Add_FormClosing({
    param($s, $ev)
    if ($Sync.Ocupado) {
        $ev.Cancel = $true
        Mostrar-Aviso 'Todavía se está trabajando. Esperá a que termine para cerrar, así no se pierde nada.'
    }
})

$form.Add_Resize({ Ajustar-Tamanos })

$form.Add_Shown({
    Cargar-Datos
    if ($script:Datos.Auto) { Segmentos-Marcar $segAuto 'si' } else { Segmentos-Marcar $segAuto 'no' }
    $txtNext.Text = $script:Datos.NextId
    if ($script:Datos.Tema -and @('Violeta', 'Azul') -notcontains $script:Datos.Tema) { Aplicar-Tema $script:Datos.Tema }
    Mostrar-Seccion 'Resumen'
    Menu-Scroll 0
    Ajustar-Tamanos
    $reloj.Start()
    $relojConexion.Start()
    if (-not (Test-Path -LiteralPath $AdbPath)) {
        $lblConexion.Text = 'Buscando platform-tools...'; $lblConexion.Refresh()
        $hallada = Buscar-Adb $true
        if ($hallada) { Poner-CarpetaAdb $hallada; Log ('Encontré adb en: ' + $hallada) }
        else {
            $lblConexion.Text = 'Falta la carpeta platform-tools'
            Mostrar-Confirmacion ('No encontré la carpeta "platform-tools" (la que tiene adb.exe).' + "`n`n" + 'Tocá "Buscar carpeta" y elegila. Queda guardada para la próxima vez.') 'Buscar carpeta' {
                if (Pedir-CarpetaAdb) { $null = Ejecutar 'start-server'; if (Revisar-Conexion) { Iniciar-Refresco } }
            }
            return
        }
    }
    Log 'Conectando con el celular...'
    $null = Ejecutar 'start-server'
    if (Revisar-Conexion) {
        Log 'Celular conectado. Elegí qué hacer en el menú de arriba a la izquierda.'
        Iniciar-Refresco
    } else {
        Log 'Conectá el celular por cable (con la Depuración USB activada).'
    }
})

$DescBotones = [ordered]@{
    'OPTIMIZAR TODO' = 'Aplica de una vez todos los ajustes seguros en el celular. Después podés deshacer cada uno en "Cambios activos".'
    'Volver todo como estaba' = 'Deshace todos los cambios del programa en el celular.'
    'Deshacer las marcadas' = 'Vuelve atrás solo los cambios que marcaste en la lista.'
    'Reconectar' = 'Vuelve a buscar el celular conectado por cable USB.'
    'Reiniciar celular' = 'Reinicia el celular para que se apliquen los cambios que lo necesitan.'
    'Actualizar lista' = 'Vuelve a revisar el celular y muestra la lista al día.'
    'Marcar todas' = 'Marca todos los elementos de la lista de una vez.'
    'Copiar' = 'Copia lo que pasó en el registro, por si lo querés mandar o guardar.'
    'Cerrar marcadas' = 'Cierra las apps marcadas para liberar memoria del celular.'
    'Cerrar todas las apps' = 'Cierra todas las apps abiertas del celular.'
    'Modo rendimiento' = 'Los juegos marcados se abren siempre en modo rendimiento: más FPS, gastan más batería.'
    'Modo normal' = 'Los juegos marcados vuelven a abrirse en modo normal.'
    'Bloquear marcadas' = 'Las apps marcadas ya no pueden despertar el celular a cada rato: ahorra batería.'
    'Permitir marcadas' = 'Las apps marcadas vuelven a poder despertar el celular.'
    'Desinstalar marcadas' = 'Desinstala las apps marcadas del celular.'
    'Instalar app (.apk)' = 'Instala en el celular una app que tengas guardada en la PC.'
    'Activar pausa' = 'Si no usás la app por meses, el celular la duerme y ahorra espacio.'
    'Desactivar pausa' = 'La app nunca se duerme. Ideal para bancos, alarmas y trabajo.'
    'Restringir marcadas' = 'Las apps marcadas no trabajan por atrás: ahorra batería.'
    'Dejar libres marcadas' = 'Las apps marcadas vuelven a trabajar por atrás.'
    'Apagar marcadas' = 'Apaga las apps del sistema marcadas sin desinstalarlas.'
    'Volver a activar marcadas' = 'Vuelve a encender las apps del sistema marcadas.'
    'Ver la marcada en Play Store' = 'Abre la app marcada en la Play Store del celular.'
    'Actualizar todas en Play Store' = 'Abre la Play Store en el celular para actualizar todo.'
    'Limpiar las marcadas' = 'Borra los archivos temporales de las apps marcadas. No borra tus datos.'
    'Limpiar todas las apps' = 'Borra los archivos temporales de todas las apps. No borra tus datos.'
    'Empezar concentración' = 'Bloquea las apps marcadas y activa "No molestar" hasta la hora elegida.'
    'Terminar ahora' = 'Termina la concentración antes de tiempo.'
    'Elegir archivos' = 'Elegí archivos de la PC para pasarlos al celular.'
    'Elegir carpeta' = 'Elegí una carpeta de la PC para pasarla al celular.'
    'Mover a la PC' = 'Pasa fotos y videos del celular a la PC y libera espacio en el celular.'
    'Cambiar carpeta' = 'Cambia la carpeta de la PC donde se guardan las cosas del celular.'
    'Escribir en el celular' = 'Escribe en el celular lo que tipeás en la PC.'
    'Abrir como link en el celular' = 'Abre en el celular el link que pegues.'
    'Crear recordatorio' = 'Crea una alarma o recordatorio en el celular.'
    'Ver alarmas en el celular' = 'Abre las alarmas del celular.'
    'Activar bloqueo' = 'Activa en el celular el filtro de páginas con tu código de NextDNS.'
    'Quitar bloqueo' = 'Saca el filtro de páginas del celular.'
    'Abrir NextDNS' = 'Abre la página de NextDNS para crear o configurar tu filtro.'
    'Borrar lista' = 'Borra de la pantalla la lista de notificaciones.'
}

# ==========================================================
#   Cartelito con la descripción de cada botón (al pasar el mouse)
# ==========================================================
$cartelDesc = New-Object System.Windows.Forms.Panel
$cartelDesc.Visible = $false
$cartelDesc.BackColor = $cFondo
$cartelDesc.Tag = ''
Doble-Buffer $cartelDesc
$cartelDesc.Add_Paint({
    param($s, $e)
    $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
    $g.Clear($cFondo)
    $r = Ruta-Redonda 0 0 ($s.Width - 1) ($s.Height - 1) 10
    $g.FillPath((Pincel $cPanel2), $r)
    $lp = New-Object System.Drawing.Pen($cAcentoSuave, 1); $g.DrawPath($lp, $r); $lp.Dispose(); $r.Dispose()
    $fl = [System.Windows.Forms.TextFormatFlags]'WordBreak, Left, Top, NoPrefix'
    [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$s.Tag, $fChica, (New-Object System.Drawing.Rectangle(12, 8, ($s.Width - 24), ($s.Height - 14))), $cTexto, $fl)
})
$form.Controls.Add($cartelDesc)
function Mostrar-Cartel($btn, [string]$texto) {
    $ancho = 300
    $med = [System.Windows.Forms.TextRenderer]::MeasureText($texto, $fChica, (New-Object System.Drawing.Size(($ancho - 24), 1000)), [System.Windows.Forms.TextFormatFlags]'WordBreak')
    $cartelDesc.Size = New-Object System.Drawing.Size($ancho, ($med.Height + 18))
    $cartelDesc.Tag = $texto
    $pt = $form.PointToClient($btn.PointToScreen((New-Object System.Drawing.Point(0, ($btn.Height + 6)))))
    $x = [Math]::Min($pt.X, $form.ClientSize.Width - $ancho - 10)
    $y = $pt.Y
    if ($y + $cartelDesc.Height -gt $form.ClientSize.Height - 6) { $y = $form.PointToClient($btn.PointToScreen((New-Object System.Drawing.Point(0, 0)))).Y - $cartelDesc.Height - 6 }
    $cartelDesc.Location = New-Object System.Drawing.Point([Math]::Max(6, $x), $y)
    $cartelDesc.Visible = $true
    $cartelDesc.BringToFront()
    $cartelDesc.Invalidate()
}
foreach ($b in @($script:EstBtn.Keys)) {
    $txt = [string]$b.Text
    if ($DescBotones.Contains($txt)) {
        $b.Add_MouseEnter({ Mostrar-Cartel $this $DescBotones[[string]$this.Text] })
        $b.Add_MouseLeave({ $cartelDesc.Visible = $false })
        $b.Add_MouseDown({ $cartelDesc.Visible = $false })
    }
}


# ==========================================================
#   Compactar: todo un poco más chico para aprovechar el espacio
# ==========================================================
$script:Esc = 0.86
function Dentro-Opciones($c) { $p = $c.Parent; while ($p) { if ($p -eq $opciones) { return $true }; $p = $p.Parent }; return $false }
function Compactar-Hijos($padre) {
    $f = $script:Esc
    foreach ($c in @($padre.Controls)) {
        if ($c -eq $script:secDash) { continue }
        $h = $c.Height
        if ($c -is [System.Windows.Forms.TextBox] -or $h -le 32) {
            $c.Top = [Math]::Max(0, [int][Math]::Round(($c.Top + $h / 2) * $f - $h / 2))
        } else {
            $c.Top = [int][Math]::Round($c.Top * $f)
            $c.Height = [int][Math]::Round($h * $f)
        }
        if ($c.Tag -is [hashtable] -and $c.Tag.ContainsKey('Fila')) { $c.Tag.Fila = [Math]::Max(30, [int][Math]::Round($c.Tag.Fila * $f)) }
        elseif ($c.Controls.Count -gt 0) { Compactar-Hijos $c }
    }
}
foreach ($e in $script:Layout) {
    if (-not (Dentro-Opciones $e.C)) { continue }
    if ($e.Abajo -gt 0) { $e.Abajo = [int][Math]::Round($e.Abajo * $script:Esc) }
    if ($e.Llenar -gt 0) { $e.Llenar = [int][Math]::Round($e.Llenar * $script:Esc) }
}
foreach ($kk in @($secciones.Keys)) { if ($kk -eq 'Inicio') { continue }; Compactar-Hijos $secciones[$kk] }
$opciones.Padding = New-Object System.Windows.Forms.Padding(18, 12, 16, 10)


# ==========================================================
#   Pestañas que se deslizan con la rueda del mouse (para ventanas chicas)
# ==========================================================
$script:Desp = @{}
if (-not ('RedibujoOpt' -as [type])) { Add-Type 'using System; using System.Runtime.InteropServices; public static class RedibujoOpt { [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr h, int m, IntPtr w, IntPtr l); }' }
$excluir = @{}
foreach ($e in $script:Layout) { if (($e.Abajo -gt 0 -or $e.Llenar -ge 0) -and $e.C.Parent) { $excluir[$e.C.Parent.GetHashCode()] = 1 } }
function Agregar-Rueda($c, $panel) {
    if ($c.Tag -is [hashtable] -and $c.Tag.ContainsKey('Vis')) { return }   # las listas ya se deslizan solas
    $c.Add_MouseWheel({ param($s, $e) $p = $script:DespDe[$s.GetHashCode()]; if ($p) { Desp-Mover $p ([int](-$e.Delta / 120 * 50)) } })
    $script:DespDe[$c.GetHashCode()] = $panel
    foreach ($h in $c.Controls) { Agregar-Rueda $h $panel }
}
$script:DespDe = @{}
foreach ($p in @($script:PanelesPestana)) {
    if ($excluir.ContainsKey($p.GetHashCode())) { continue }
    $barra = New-Object System.Windows.Forms.Panel
    $barra.Width = 4
    $barra.BackColor = $cAcentoSuave
    $barra.Visible = $false
    $p.Controls.Add($barra)
    $script:Desp[$p.GetHashCode()] = @{ P = $p; Off = 0; Barra = $barra }
    Agregar-Rueda $p $p
}
function Desp-Mover($p, [int]$delta) {
    $st = $script:Desp[$p.GetHashCode()]
    if (-not $st) { return }
    $fondo = 0
    foreach ($c in $p.Controls) { if ($c -ne $st.Barra -and $c.Visible -and ($c.Bottom + $st.Off) -gt $fondo) { $fondo = $c.Bottom + $st.Off } }
    $maximo = [Math]::Max(0, $fondo - $p.ClientSize.Height + 12)
    $nuevo = [Math]::Max(0, [Math]::Min($maximo, $st.Off + $delta))
    $d = $nuevo - $st.Off
    if ($d -ne 0) {
        # Se congela el dibujo mientras se mueve todo y se dibuja una sola vez al final (sin parpadeo ni filas fantasma)
        [RedibujoOpt]::SendMessage($p.Handle, 0x0B, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
        $p.SuspendLayout()
        foreach ($c in $p.Controls) { if ($c -ne $st.Barra) { $c.Top -= $d } }
        $p.ResumeLayout()
        [RedibujoOpt]::SendMessage($p.Handle, 0x0B, [IntPtr]1, [IntPtr]::Zero) | Out-Null
        $p.Invalidate($true)
        $p.Update()
        $st.Off = $nuevo
    }
    if ($maximo -gt 0) {
        $alto = [Math]::Max(30, [int]($p.ClientSize.Height * $p.ClientSize.Height / ($fondo + 12)))
        $st.Barra.Height = $alto
        $st.Barra.Left = $p.ClientSize.Width - 5
        $st.Barra.Top = [int](($p.ClientSize.Height - $alto) * $st.Off / $maximo)
        $st.Barra.Visible = $true
        $st.Barra.BringToFront()
    } else { $st.Barra.Visible = $false }
}
function Refrescar-Desplazables { foreach ($st in @($script:Desp.Values)) { if ($st.P.Visible) { Desp-Mover $st.P 0 } } }
$script:DespListo = $true

$form.Add_FormClosed({
    try { $Sync.PararMini = $true } catch {}
    try { $reloj.Stop() } catch {}
    try { $relojConexion.Stop() } catch {}
    try { $icono.Visible = $false; $icono.Dispose() } catch {}
})

function Modulo-Celular { $form }
Export-ModuleMember -Function 'Modulo-Celular'
