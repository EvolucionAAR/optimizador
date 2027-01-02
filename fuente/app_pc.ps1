# ==========================================================
#   OPTIMIZADOR DE PC
#   Se abre con "Abrir_Optimizador_PC.bat" (pide permiso de administrador)
# ==========================================================

$ErrorActionPreference = 'Continue'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName Microsoft.VisualBasic

if (-not ('Win32Ayuda' -as [type])) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Win32Ayuda {
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint a, uint b, int[] c, uint d);
    [DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint a, uint b, IntPtr c, uint d);
    [StructLayout(LayoutKind.Sequential)] public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
    [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LASTINPUTINFO i);
    public static uint SegundosInactivo() { LASTINPUTINFO i = new LASTINPUTINFO(); i.cbSize = (uint)Marshal.SizeOf(i); GetLastInputInfo(ref i); return ((uint)Environment.TickCount - i.dwTime) / 1000; }
}
'@
}

$CarpetaDatos = [System.IO.Path]::Combine([Environment]::GetFolderPath('ApplicationData'), 'OptimizadorPC')
$null = New-Item -ItemType Directory -Path $CarpetaDatos -Force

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
    $CarpetaDatos = [System.IO.Path]::Combine([Environment]::GetFolderPath('ApplicationData'), 'OptimizadorPC')
    $RutaOriginales = [System.IO.Path]::Combine($CarpetaDatos, 'originales.json')
    $RutaHosts = [System.IO.Path]::Combine($env:windir, 'System32\drivers\etc\hosts')

    function Log([string]$t) { $Sync.Cola.Enqueue($t) }
    function Paso([string]$t, $pct = $null) {
        $Sync.Paso = $t
        if ($null -ne $pct) { $Sync.Progreso = [double]$pct }
        Log $t
    }
    function Tamano([double]$b) {
        if ($b -ge 1GB) { return ('{0:N1} GB' -f ($b / 1GB)) }
        if ($b -ge 1MB) { return ('{0:N0} MB' -f ($b / 1MB)) }
        return ('{0:N0} KB' -f ($b / 1KB))
    }

    # Ejecuta un programa de Windows y devuelve lo que escribió
    function Correr([string]$exe, [string]$argumentos, [switch]$EnVivo) {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $exe
        $psi.Arguments = $argumentos
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $oem = [System.Text.Encoding]::GetEncoding([System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
        $psi.StandardOutputEncoding = $oem
        $psi.StandardErrorEncoding = $oem
        $lineas = New-Object 'System.Collections.Generic.List[string]'
        try { $proc = [System.Diagnostics.Process]::Start($psi) } catch { $lineas.Add('error: ' + $_.Exception.Message); return , $lineas }
        $err = $proc.StandardError.ReadToEndAsync()
        while ($null -ne ($l = $proc.StandardOutput.ReadLine())) {
            $l = $l -replace "`0", ''
            if (-not $l.Trim()) { continue }
            $lineas.Add($l)
            if ($EnVivo) { Log ('   ' + $l.Trim()) }
        }
        $proc.WaitForExit()
        foreach ($x in ($err.Result -split "`r?`n")) { if ($x.Trim()) { $lineas.Add($x) } }
        return , $lineas
    }

    function Tamano-Carpeta([string]$dir, [string]$filtro = '*') {
        [double]$b = 0
        if (-not $dir -or -not [System.IO.Directory]::Exists($dir)) { return 0 }
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter $filtro -Recurse -Force -File -ErrorAction SilentlyContinue)) { $b += $f.Length }
        return $b
    }

    # Borra lo que hay ADENTRO de una carpeta (no la carpeta). Lo que está en uso se saltea solo.
    function Vaciar-Carpeta([string]$dir, [string]$filtro = '*') {
        [double]$libre = 0
        if (-not $dir -or -not [System.IO.Directory]::Exists($dir)) { return 0 }
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter $filtro -Recurse -Force -File -ErrorAction SilentlyContinue)) {
            try { $t = $f.Length; Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; $libre += $t } catch {}
        }
        if ($filtro -eq '*') {
            foreach ($d in @(Get-ChildItem -LiteralPath $dir -Force -Directory -ErrorAction SilentlyContinue)) {
                try { Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction Stop } catch {}
            }
        }
        return $libre
    }

    # ---------- Valores originales (para poder deshacer todo) ----------
    function Leer-Originales {
        if (Test-Path -LiteralPath $RutaOriginales) {
            try {
                $j = [System.IO.File]::ReadAllText($RutaOriginales) | ConvertFrom-Json
                $h = @{}
                foreach ($p in $j.PSObject.Properties) {
                    $sub = @{}
                    foreach ($q in $p.Value.PSObject.Properties) {
                        if ($q.Name -match '^[^|]{1,2}\|' ) { continue }
                        $sub[$q.Name] = $q.Value
                    }
                    if ($sub.Count -gt 0 -or @($p.Value.PSObject.Properties).Count -eq 0) { $h[$p.Name] = $sub }
                }
                return $h
            } catch {}
        }
        return @{}
    }
    function Guardar-Originales($h) {
        $tmp = $RutaOriginales + '.tmp'
        [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $h -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $RutaOriginales -Force
    }

    function Leer-Reg([string]$ruta, [string]$nombre) {
        try { return (Get-ItemProperty -LiteralPath $ruta -Name $nombre -ErrorAction Stop).$nombre } catch { return $null }
    }
    function Poner-Reg([string]$ruta, [string]$nombre, $valor, [string]$tipo) {
        if (-not (Test-Path -LiteralPath $ruta)) { $null = New-Item -Path $ruta -Force }
        $null = New-ItemProperty -LiteralPath $ruta -Name $nombre -Value $valor -PropertyType $tipo -Force
    }

    # Ajustes simples de registro: [ruta, nombre, tipo, valor deseado]
    $Ajustes = @{
        visual    = @(
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects', 'VisualFXSetting', 'DWord', 2),
            @('HKCU:\Control Panel\Desktop\WindowMetrics', 'MinAnimate', 'String', '0'),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'TaskbarAnimations', 'DWord', 0),
            @('HKCU:\Control Panel\Desktop', 'UserPreferencesMask', 'Binary', [byte[]](0x90, 0x12, 0x03, 0x80, 0x10, 0x00, 0x00, 0x00)))
        transp    = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize', 'EnableTransparency', 'DWord', 0))
        fondoapps = @(
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications', 'GlobalUserDisabled', 'DWord', 1),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Search', 'BackgroundAppGlobalToggle', 'DWord', 0))
        gamemode  = @(
            @('HKCU:\Software\Microsoft\GameBar', 'AutoGameModeEnabled', 'DWord', 1),
            @('HKCU:\Software\Microsoft\GameBar', 'AllowAutoGameMode', 'DWord', 1))
        dvr       = @(
            @('HKCU:\System\GameConfigStore', 'GameDVR_Enabled', 'DWord', 0),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR', 'AppCaptureEnabled', 'DWord', 0))
        mouse     = @(
            @('HKCU:\Control Panel\Mouse', 'MouseSpeed', 'String', '0'),
            @('HKCU:\Control Panel\Mouse', 'MouseThreshold1', 'String', '0'),
            @('HKCU:\Control Panel\Mouse', 'MouseThreshold2', 'String', '0'))
        hags      = @(@('HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers', 'HwSchMode', 'DWord', 2))
        ventana   = @(@('HKCU:\Software\Microsoft\DirectX\UserGpuPreferences', 'DirectXUserGlobalSettings', 'String', 'SwapEffectUpgradeEnable=1;'))
        toast     = @(
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications', 'ToastEnabled', 'DWord', 0),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings', 'NOC_GLOBAL_SETTING_TOASTS_ENABLED', 'DWord', 0))
        clip      = @(@('HKCU:\Software\Microsoft\Clipboard', 'EnableClipboardHistory', 'DWord', 1))
        inicio    = @(@('HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power', 'HiberbootEnabled', 'DWord', 1))
        telemetria = @(
            @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection', 'AllowTelemetry', 'DWord', 0),
            @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection', 'DoNotShowFeedbackNotifications', 'DWord', 1))
        anuncios  = @(
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo', 'Enabled', 'DWord', 0),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Privacy', 'TailoredExperiencesWithDiagnosticDataEnabled', 'DWord', 0))
        sugerencias = @(
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', 'SubscribedContent-338388Enabled', 'DWord', 0),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', 'SubscribedContent-338389Enabled', 'DWord', 0),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', 'SubscribedContent-353694Enabled', 'DWord', 0),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', 'SubscribedContent-353696Enabled', 'DWord', 0),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', 'SystemPaneSuggestionsEnabled', 'DWord', 0),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', 'SilentInstalledAppsEnabled', 'DWord', 0))
        actividad = @(
            @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\System', 'PublishUserActivities', 'DWord', 0),
            @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\System', 'UploadUserActivities', 'DWord', 0))
        busquedaweb = @(@('HKCU:\Software\Policies\Microsoft\Windows\Explorer', 'DisableSearchBoxSuggestions', 'DWord', 1))
        respuesta = @(@('HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl', 'Win32PrioritySeparation', 'DWord', 38))
        throttling = @(@('HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling', 'PowerThrottlingOff', 'DWord', 1))
        menus     = @(
            @('HKCU:\Control Panel\Desktop', 'MenuShowDelay', 'String', '0'),
            @('HKCU:\Control Panel\Mouse', 'MouseHoverTime', 'String', '10'))
        arranqueapps = @(
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize', 'StartupDelayInMSec', 'DWord', 0),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize', 'WaitForIdleState', 'DWord', 0))
        cierre    = @(
            @('HKCU:\Control Panel\Desktop', 'WaitToKillAppTimeout', 'String', '2000'),
            @('HKCU:\Control Panel\Desktop', 'HungAppTimeout', 'String', '1000'),
            @('HKLM:\SYSTEM\CurrentControlSet\Control', 'WaitToKillServiceTimeout', 'String', '2000'))
        mmcss     = @(
            @('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile', 'SystemResponsiveness', 'DWord', 0),
            @('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games', 'GPU Priority', 'DWord', 8),
            @('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games', 'Priority', 'DWord', 6),
            @('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games', 'Scheduling Category', 'String', 'High'),
            @('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile\Tasks\Games', 'SFIO Priority', 'String', 'High'))
        red       = @(@('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile', 'NetworkThrottlingIndex', 'DWord', -1))
        timer     = @(@('HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel', 'GlobalTimerResolutionRequests', 'DWord', 1))
        pantallacompleta = @(
            @('HKCU:\System\GameConfigStore', 'GameDVR_FSEBehaviorMode', 'DWord', 2),
            @('HKCU:\System\GameConfigStore', 'GameDVR_HonorUserFSEBehaviorMode', 'DWord', 1),
            @('HKCU:\System\GameConfigStore', 'GameDVR_FSEBehavior', 'DWord', 2),
            @('HKCU:\System\GameConfigStore', 'GameDVR_DXGIHonorFSEWindowsCompatible', 'DWord', 1))
        vbs       = @(@('HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity', 'Enabled', 'DWord', 0))
        usb       = @(@('HKLM:\SYSTEM\CurrentControlSet\Services\USB', 'DisableSelectiveSuspend', 'DWord', 1))
        entrega   = @(@('HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization', 'DODownloadMode', 'DWord', 0))
        redahorro = @()
        widgets   = @(
            @('HKLM:\SOFTWARE\Policies\Microsoft\Dsh', 'AllowNewsAndInterests', 'DWord', 0),
            @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds', 'EnableFeeds', 'DWord', 0),
            @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot', 'TurnOffWindowsCopilot', 'DWord', 1),
            @('HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot', 'TurnOffWindowsCopilot', 'DWord', 1),
            @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'ShowCopilotButton', 'DWord', 0))
        edge      = @(
            @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'StartupBoostEnabled', 'DWord', 0),
            @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'BackgroundModeEnabled', 'DWord', 0))
        doh       = @(
            @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'DnsOverHttpsMode', 'String', 'off'),
            @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'DnsOverHttpsMode', 'String', 'off'),
            @('HKLM:\SOFTWARE\Policies\BraveSoftware\Brave', 'DnsOverHttpsMode', 'String', 'off'),
            @('HKLM:\SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS', 'Enabled', 'DWord', 0),
            @('HKLM:\SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS', 'Locked', 'DWord', 1))
        # ----- Windows 11 (debloat) -----
        w_defender = @(@('HKLM:\SOFTWARE\Policies\Microsoft\Windows Defender\Spynet', 'SubmitSamplesConsent', 'DWord', 2))
        w_ubic = @(@('HKLM:\SOFTWARE\Policies\Microsoft\Windows\LocationAndSensors', 'DisableLocation', 'DWord', 1))
        w_finddev = @(@('HKLM:\SOFTWARE\Policies\Microsoft\FindMyDevice', 'AllowFindMyDevice', 'DWord', 0))
        w_tipsbloqueo = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', 'SubscribedContent-338387Enabled', 'DWord', 0), @('HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager', 'RotatingLockScreenOverlayEnabled', 'DWord', 0))
        w_ads365 = @(@('HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent', 'DisableConsumerAccountStateContent', 'DWord', 1))
        w_homeconfig = @(@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Explorer', 'SettingsPageVisibility', 'String', 'hide:home'))
        w_recall = @(@('HKCU:\Software\Policies\Microsoft\Windows\WindowsAI', 'DisableAIDataAnalysis', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI', 'DisableAIDataAnalysis', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI', 'AllowRecallEnablement', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI', 'TurnOffSavingSnapshots', 'DWord', 1), @('HKCU:\Software\Policies\Microsoft\Windows\WindowsAI', 'DisableClickToDo', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI', 'DisableClickToDo', 'DWord', 1), @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'RecallPin', 'DWord', 0))
        w_aisvc = @(@('HKLM:\SYSTEM\CurrentControlSet\Services\WSAIFabricSvc', 'Start', 'DWord', 3))
        w_officecop = @(@('HKCU:\Software\Microsoft\Office\16.0\Word\Options', 'EnableCopilot', 'DWord', 0), @('HKCU:\Software\Microsoft\Office\16.0\Excel\Options', 'EnableCopilot', 'DWord', 0), @('HKCU:\Software\Microsoft\Office\16.0\PowerPoint\Options', 'Enable Copilot in Settings', 'DWord', 0), @('HKCU:\Software\Microsoft\Office\16.0\OneNote\Options\Copilot', 'CopilotEnabled', 'DWord', 0), @('HKCU:\Software\Microsoft\Office\16.0\OneNote\Options\Copilot', 'CopilotNotebooksEnabled', 'DWord', 0), @('HKCU:\Software\Microsoft\Office\16.0\OneNote\Options\Copilot', 'CopilotSkittleEnabled', 'DWord', 0))
        w_paintai = @(@('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint', 'DisableCocreator', 'DWord', 1), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint', 'DisableGenerativeFill', 'DWord', 1), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint', 'DisableImageCreator', 'DWord', 1), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint', 'DisableGenerativeErase', 'DWord', 1), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\Paint', 'DisableRemoveBackground', 'DWord', 1))
        w_notepadai = @(@('HKLM:\SOFTWARE\Policies\WindowsNotepad', 'DisableAIFeatures', 'DWord', 1))
        w_edgeai = @(@('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'CopilotCDPPageContext', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'CopilotPageContext', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'HubsSidebarEnabled', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'Microsoft365CopilotChatIconEnabled', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'EdgeEntraCopilotPageContext', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'EdgeHistoryAISearchEnabled', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'ComposeInlineEnabled', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'GenAILocalFoundationalModelSettings', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'NewTabPageBingChatEnabled', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'BuiltInAIAPIsEnabled', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'AIGenThemesEnabled', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'ShareBrowsingHistoryWithCopilotSearchAllowed', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'CopilotCoworkToolActionsEnabled', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'CopilotAddressBarSuggestionsEnabled', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'CopilotNewTabPageEnabled', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'M365LinksAutoOpenCopilotEnabled', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'RemixAvailability', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'BlueprintGWAAvailability', 'DWord', 0))
        w_chromeai = @(@('HKLM:\SOFTWARE\Policies\Google\Chrome', 'AIModeSettings', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'AutofillPredictionSettings', 'DWord', 2), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'ChromeSuggestionsSettings', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'CreateThemesSettings', 'DWord', 2), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'DevToolsGenAiSettings', 'DWord', 2), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'FindAndFillWithGeminiSettings', 'DWord', 2), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'GeminiSettings', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'GeminiSparkSettings', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'GenAILocalFoundationalModelSettings', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'HelpMeWriteSettings', 'DWord', 2), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'HistorySearchSettings', 'DWord', 2), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'SearchContentSharingSettings', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'SmartTabSharingSettings', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'TabCompareSettings', 'DWord', 2), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'ThirdPartyAiChatSettings', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Google\Chrome', 'VoiceTypingSettings', 'DWord', 2))
        w_bing = @(@('HKCU:\Software\Policies\Microsoft\Windows\Explorer', 'DisableSearchBoxSuggestions', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search', 'AllowCortana', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search', 'CortanaConsent', 'DWord', 0))
        w_cloudsearch = @(@('HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search', 'AllowCloudSearch', 'DWord', 0))
        w_storesug = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings', 'IsStoreSuggestionsEnabled', 'DWord', 0))
        w_webview = @(@('HKLM:\SYSTEM\CurrentControlSet\Control\FeatureManagement\Overrides\8\1694661260', 'EnabledState', 'DWord', 1))
        w_startrec = @(@('HKCU:\SOFTWARE\Policies\Microsoft\Windows\Explorer', 'HideRecommendedSection', 'DWord', 1))
        w_startphone = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Start\Companions\Microsoft.YourPhone_8wekyb3d8bbwe', 'IsEnabled', 'DWord', 0))
        w_startuser = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Start', 'HideUserInformation', 'DWord', 1))
        w_tbizq = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'TaskbarAl', 'DWord', 0))
        w_taskview = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'ShowTaskViewButton', 'DWord', 0))
        w_endtask = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings', 'TaskbarEndTask', 'DWord', 1))
        w_lastactive = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'LastActiveClick', 'DWord', 1))
        w_ext = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'HideFileExt', 'DWord', 0))
        w_ocultos = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'Hidden', 'DWord', 1))
        w_home = @(@('HKCU:\Software\Classes\CLSID\{f874310e-b6b7-47dc-bc84-b9e6b38f5903}', '@', 'String', 'CLSID_MSGraphHomeFolder'), @('HKCU:\Software\Classes\CLSID\{f874310e-b6b7-47dc-bc84-b9e6b38f5903}', 'System.IsPinnedToNameSpaceTree', 'DWord', 0), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowHome', 'CheckedValue', 'DWord', 1), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowHome', 'DefaultValue', 'DWord', 0), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowHome', 'HKeyRoot', 'DWord', -2147483647), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowHome', 'Id', 'DWord', 13), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowHome', 'RegPath', 'String', 'Software\\Classes\\CLSID\\{f874310e-b6b7-47dc-bc84-b9e6b38f5903}'), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowHome', 'Text', 'String', 'Show Home'), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowHome', 'Type', 'String', 'checkbox'), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowHome', 'UncheckedValue', 'DWord', 0), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowHome', 'ValueName', 'String', 'System.IsPinnedToNameSpaceTree'))
        w_gallery = @(@('HKCU:\Software\Classes\CLSID\{e88865ea-0e1c-4e20-9aa6-edcd0212c87c}', 'System.IsPinnedToNameSpaceTree', 'DWord', 0), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowGallery', 'CheckedValue', 'DWord', 1), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowGallery', 'DefaultValue', 'DWord', 0), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowGallery', 'HKeyRoot', 'DWord', -2147483647), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowGallery', 'Id', 'DWord', 13), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowGallery', 'RegPath', 'String', 'Software\\Classes\\CLSID\\{e88865ea-0e1c-4e20-9aa6-edcd0212c87c}'), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowGallery', 'Text', 'String', 'Show Gallery'), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowGallery', 'Type', 'String', 'checkbox'), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowGallery', 'UncheckedValue', 'DWord', 0), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowGallery', 'ValueName', 'String', 'System.IsPinnedToNameSpaceTree'))
        w_onedrive = @(@('HKCU:\Software\Classes\CLSID\{018D5C66-4533-4307-9B53-224DE2ED1FE6}', 'System.IsPinnedToNameSpaceTree', 'DWord', 0), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowOneDrive', 'CheckedValue', 'DWord', 1), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowOneDrive', 'DefaultValue', 'DWord', 0), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowOneDrive', 'HKeyRoot', 'DWord', -2147483647), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowOneDrive', 'Id', 'DWord', 13), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowOneDrive', 'RegPath', 'String', 'Software\\Classes\\CLSID\\{018D5C66-4533-4307-9B53-224DE2ED1FE6}'), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowOneDrive', 'Text', 'String', 'Show OneDrive'), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowOneDrive', 'Type', 'String', 'checkbox'), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowOneDrive', 'UncheckedValue', 'DWord', 0), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced\NavPane\ShowOneDrive', 'ValueName', 'String', 'System.IsPinnedToNameSpaceTree'))
        w_preload = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'ShouldPrelaunchFileExplorer', 'DWord', 0))
        w_menuclasico = @(@('HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32', '@', 'String', ''), @('HKCU:\Software\Classes\CLSID\{51668040-5e31-4023-bbe3-149163bd80f1}\InprocServer32', '@', 'String', ''))
        w_storagesense = @(@('HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy', '01', 'DWord', 0))
        w_startupdelay = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize', 'Startupdelayinmsec', 'DWord', 0), @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Serialize', 'WaitForIdleState', 'DWord', 0))
        w_lockscreen = @(@('HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization', 'NoLockScreen', 'DWord', 1))
        w_standbynet = @(@('HKLM:\SOFTWARE\Policies\Microsoft\Power\PowerSettings\f15576e8-98b7-4186-b944-eafa664402d9', 'ACSettingIndex', 'DWord', 0), @('HKLM:\SOFTWARE\Policies\Microsoft\Power\PowerSettings\f15576e8-98b7-4186-b944-eafa664402d9', 'DCSettingIndex', 'DWord', 0))
        w_gamebar = @(@('HKCU:\SOFTWARE\Microsoft\GameBar', 'UseNexusForGameBarEnabled', 'DWord', 0), @('HKCR:\ms-gamebar', '@', 'String', 'URL:ms-gamebar'), @('HKCR:\ms-gamebar', 'URL Protocol', 'String', ''), @('HKCR:\ms-gamebar', 'NoOpenWith', 'String', ''), @('HKCR:\ms-gamebar\shell\open\command', '@', 'String', '%SystemRoot%/System32/systray.exe'), @('HKCR:\ms-gamebarservices', '@', 'String', 'URL:ms-gamebarservices'), @('HKCR:\ms-gamebarservices', 'URL Protocol', 'String', ''), @('HKCR:\ms-gamebarservices', 'NoOpenWith', 'String', ''), @('HKCR:\ms-gamebarservices\shell\open\command', '@', 'String', '%SystemRoot%/System32/systray.exe'))
        w_updasap = @(@('HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings', 'IsContinuousInnovationOptedIn', 'DWord', 0))
        w_noreboot = @(@('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU', 'NoAutoRebootWithLoggedOnUsers', 'DWord', 1), @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU', 'AUOptions', 'DWord', 4))
        w_nodrivers = @(@('HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate', 'ExcludeWUDriversInQualityUpdate', 'DWord', 1), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\DriverSearching', 'SearchOrderConfig', 'DWord', 3), @('HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UpdatePolicy\PolicyState', 'ExcludeWUDrivers', 'DWord', 1))
        w_noautoapp = @(@('HKLM:\SOFTWARE\Policies\Microsoft\Windows\Device Metadata', 'PreventDeviceMetadataFromNetwork', 'DWord', 1), @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Device Installer', 'DisableCoInstallers', 'DWord', 1), @('HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager', 'DisableWpbtExecution', 'DWord', 1))
        w_bitlocker = @(@('HKLM:\SYSTEM\CurrentControlSet\Control\BitLocker', 'PreventDeviceEncryption', 'DWord', 1))
        w_nosnap = @(@('HKCU:\Control Panel\Desktop', 'WindowArrangementActive', 'String', '0'))
        w_nosnapassist = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'SnapAssist', 'DWord', 0))
        w_nosnaplayout = @(@('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'EnableSnapBar', 'DWord', 0), @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'EnableSnapAssistFlyout', 'DWord', 0))
        w_altab = @(@('HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'MultiTaskingAltTabFilter', 'DWord', 3))
        w_brave = @(@('HKLM:\Software\Policies\BraveSoftware\Brave', 'BraveVPNDisabled', 'DWord', 1), @('HKLM:\Software\Policies\BraveSoftware\Brave', 'BraveWalletDisabled', 'DWord', 1), @('HKLM:\Software\Policies\BraveSoftware\Brave', 'BraveAIChatEnabled', 'DWord', 0), @('HKLM:\Software\Policies\BraveSoftware\Brave', 'BraveRewardsDisabled', 'DWord', 1), @('HKLM:\Software\Policies\BraveSoftware\Brave', 'BraveTalkDisabled', 'DWord', 1), @('HKLM:\Software\Policies\BraveSoftware\Brave', 'BraveNewsDisabled', 'DWord', 1))
    }

    # Devuelve los valores de un ajuste como lista, aunque tenga uno solo
    function Lista-Ajuste([string]$k) {
        $l = $Ajustes[$k]
        if ($null -eq $l) { return , @() }
        if ($l.Count -gt 0 -and $l[0] -is [string]) { return , @(, $l) }
        return , $l
    }

    function Aplicar-Mouse {
        # Hace que el cambio del mouse se note al instante, sin reiniciar
        $sp = [int](Leer-Reg 'HKCU:\Control Panel\Mouse' 'MouseSpeed')
        $t1 = [int](Leer-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold1')
        $t2 = [int](Leer-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold2')
        try { [void][Win32Ayuda]::SystemParametersInfo(0x0004, 0, [int[]]@($t1, $t2, $sp), 3) } catch {}
    }

    function Activar-Ajuste([string]$k) {
        $o = Leer-Originales
        if (-not $o.ContainsKey($k)) { $o[$k] = @{} }
        switch ($k) {
            'energia' {
                if (-not $o[$k].ContainsKey('orig')) {
                    $r = (Correr 'powercfg.exe' '/getactivescheme') -join ' '
                    if ($r -match '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})') { $o[$k]['orig'] = $matches[1] }
                }
                $nuevo = $null
                $r = (Correr 'powercfg.exe' '-duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61') -join ' '
                if ($r -match '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})') { $nuevo = $matches[1] }
                if ($nuevo) {
                    $null = Correr 'powercfg.exe' ('-changename ' + $nuevo + ' "Maximo rendimiento (Optimizador)"')
                    $null = Correr 'powercfg.exe' ('/setactive ' + $nuevo)
                    $o[$k]['nuevo'] = $nuevo
                } else {
                    $null = Correr 'powercfg.exe' '/setactive 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
                }
                Guardar-Originales $o
                return
            }
            'nucleos' {
                if (-not $o[$k].ContainsKey('ac')) {
                    $q = (Correr 'powercfg.exe' '/q SCHEME_CURRENT SUB_PROCESSOR CPMINCORES') -join "`n"
                    $vals = @([regex]::Matches($q, '0x([0-9a-fA-F]{8})') | ForEach-Object { [Convert]::ToInt32($_.Groups[1].Value, 16) })
                    if ($vals.Count -ge 2) { $o[$k]['ac'] = $vals[-2]; $o[$k]['dc'] = $vals[-1] } else { $o[$k]['ac'] = 10; $o[$k]['dc'] = 10 }
                }
                $null = Correr 'powercfg.exe' '/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 100'
                $null = Correr 'powercfg.exe' '/setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 100'
                $null = Correr 'powercfg.exe' '/setactive SCHEME_CURRENT'
                Guardar-Originales $o
                return
            }
            'redahorro' {
                # placas de red físicas: que Windows no las apague para ahorrar energía
                $base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e972-e325-11ce-bfc1-08002be10318}'
                foreach ($i in @(Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue)) {
                    if ($i.PSChildName -notmatch '^\d{4}$') { continue }
                    $car = Leer-Reg $i.PSPath 'Characteristics'
                    if ($null -eq $car -or (([int]$car) -band 4) -eq 0) { continue }
                    $clave = $i.PSPath + '|PnPCapabilities'
                    if (-not $o[$k].ContainsKey($clave)) { $v = Leer-Reg $i.PSPath 'PnPCapabilities'; if ($null -eq $v) { $o[$k][$clave] = '__no__' } else { $o[$k][$clave] = $v } }
                    Poner-Reg $i.PSPath 'PnPCapabilities' 24 'DWord'
                }
                Guardar-Originales $o
                return
            }
            'nagle' {
                $base = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces'
                foreach ($i in @(Get-ChildItem -LiteralPath $base -ErrorAction SilentlyContinue)) {
                    $ip = (Leer-Reg $i.PSPath 'DhcpIPAddress'); $ip2 = (Leer-Reg $i.PSPath 'IPAddress')
                    if (-not $ip -and -not ($ip2 -and ($ip2 -join '') -ne '')) { continue }
                    foreach ($n in 'TcpAckFrequency', 'TCPNoDelay') {
                        $clave = $i.PSPath + '|' + $n
                        if (-not $o[$k].ContainsKey($clave)) { $v = Leer-Reg $i.PSPath $n; if ($null -eq $v) { $o[$k][$clave] = '__no__' } else { $o[$k][$clave] = $v } }
                        Poner-Reg $i.PSPath $n 1 'DWord'
                    }
                }
                Guardar-Originales $o
                return
            }
        }
        foreach ($a in (Lista-Ajuste $k)) {
            $clave = $a[0] + '|' + $a[1]
            if (-not $o[$k].ContainsKey($clave)) {
                $v = Leer-Reg $a[0] $a[1]
                if ($null -eq $v) { $o[$k][$clave] = '__no__' }
                elseif ($v -is [byte[]]) { $o[$k][$clave] = 'b64:' + [Convert]::ToBase64String($v) }
                else { $o[$k][$clave] = $v }
            }
            Poner-Reg $a[0] $a[1] $a[3] $a[2]
        }
        Guardar-Originales $o
        if ($k -eq 'mouse') { Aplicar-Mouse }
        if ($k -eq 'inicio') { $null = Correr 'powercfg.exe' '/hibernate on' }
    }

    function Desactivar-Ajuste([string]$k) {
        $o = Leer-Originales
        if ($k -eq 'servicios') {
            if ($o.ContainsKey('servicios')) {
                foreach ($n in @($o['servicios'].Keys)) {
                    $t = [string]$o['servicios'][$n]; if ($t -eq 'Disabled' -or -not $t) { $t = 'Manual' }
                    try { Set-Service -Name $n -StartupType $t -ErrorAction Stop; if ($t -eq 'Automatic') { Start-Service -Name $n -ErrorAction SilentlyContinue } } catch {}
                }
                $o.Remove('servicios'); Guardar-Originales $o
            }
            return
        }
        switch ($k) {
            'nucleos' {
                $ac = 10; $dc = 10
                if ($o.ContainsKey($k)) { if ($null -ne $o[$k]['ac']) { $ac = [int]$o[$k]['ac'] }; if ($null -ne $o[$k]['dc']) { $dc = [int]$o[$k]['dc'] } }
                $null = Correr 'powercfg.exe' ('/setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES ' + $ac)
                $null = Correr 'powercfg.exe' ('/setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES ' + $dc)
                $null = Correr 'powercfg.exe' '/setactive SCHEME_CURRENT'
                $o.Remove($k); Guardar-Originales $o
                return
            }
            'energia' {
                $orig = '381b4222-f694-41f0-9685-ff5bb260df2e'
                if ($o.ContainsKey($k) -and $o[$k]['orig']) { $orig = $o[$k]['orig'] }
                $null = Correr 'powercfg.exe' ('/setactive ' + $orig)
                if ($o.ContainsKey($k) -and $o[$k]['nuevo']) { $null = Correr 'powercfg.exe' ('-delete ' + $o[$k]['nuevo']) }
                $o.Remove($k); Guardar-Originales $o
                return
            }
        }
        if ($o.ContainsKey($k)) {
            foreach ($clave in @($o[$k].Keys)) {
                $i = $clave.LastIndexOf('|')
                if ($i -lt 1) { continue }
                $ruta = $clave.Substring(0, $i); $nombre = $clave.Substring($i + 1)
                if ($ruta -notmatch ':\\|::') { continue }
                $v = $o[$k][$clave]
                $tipo = 'DWord'
                if ($k -ne 'nagle') { foreach ($a in (Lista-Ajuste $k)) { if ($a[0] -eq $ruta -and $a[1] -eq $nombre) { $tipo = $a[2] } } }
                try {
                    if ($v -eq '__no__') { Remove-ItemProperty -LiteralPath $ruta -Name $nombre -ErrorAction SilentlyContinue }
                    elseif ($v -is [string] -and $v.StartsWith('b64:')) { Poner-Reg $ruta $nombre ([Convert]::FromBase64String($v.Substring(4))) 'Binary' }
                    else { Poner-Reg $ruta $nombre $v $tipo }
                } catch {}
            }
            $o.Remove($k); Guardar-Originales $o
        } elseif ($Ajustes.ContainsKey($k)) {
            # No había nada guardado: se vuelve a lo normal de Windows
            switch ($k) {
                'visual' { Poner-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 0 'DWord'; Poner-Reg 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '1' 'String' }
                'transp' { Poner-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 1 'DWord' }
                'fondoapps' { Poner-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 0 'DWord' }
                'gamemode' { Poner-Reg 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled' 0 'DWord' }
                'dvr' { Poner-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 1 'DWord'; Poner-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 1 'DWord' }
                'mouse' { Poner-Reg 'HKCU:\Control Panel\Mouse' 'MouseSpeed' '1' 'String'; Poner-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold1' '6' 'String'; Poner-Reg 'HKCU:\Control Panel\Mouse' 'MouseThreshold2' '10' 'String' }
                'hags' { Poner-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode' 1 'DWord' }
                'ventana' { Remove-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' -Name 'DirectXUserGlobalSettings' -ErrorAction SilentlyContinue }
                'toast' { Poner-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications' 'ToastEnabled' 1 'DWord'; Poner-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings' 'NOC_GLOBAL_SETTING_TOASTS_ENABLED' 1 'DWord' }
                'clip' { Poner-Reg 'HKCU:\Software\Microsoft\Clipboard' 'EnableClipboardHistory' 0 'DWord' }
                'inicio' { Poner-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled' 0 'DWord' }
                default { foreach ($a in (Lista-Ajuste $k)) { if ($a[0] -like '*Policies*') { Remove-ItemProperty -LiteralPath $a[0] -Name $a[1] -ErrorAction SilentlyContinue } } }
            }
        }
        if ($k -eq 'mouse') { Aplicar-Mouse }
    }

    # ---------- Archivo hosts (bloquear páginas) ----------
    function Leer-Hosts { try { return @([System.IO.File]::ReadAllLines($RutaHosts)) } catch { return @() } }
    function Escribir-Hosts($lineas) {
        $copia = $RutaHosts + '.copia-optimizador'
        if (-not (Test-Path -LiteralPath $copia)) { try { Copy-Item -LiteralPath $RutaHosts -Destination $copia -Force } catch {} }
        # Si está blindado o protegido, se reintenta recuperando permisos
        $ok = $false; $err = ''
        for ($intento = 0; $intento -lt 3 -and -not $ok; $intento++) {
            $null = Correr 'takeown.exe' ('/F "' + $RutaHosts + '" /A')
            $null = Correr 'icacls.exe' ('"' + $RutaHosts + '" /grant *S-1-5-32-544:F /Q')
            if ($intento -ge 1) { $null = Correr 'icacls.exe' ('"' + $RutaHosts + '" /reset /Q') }
            try { (Get-Item -LiteralPath $RutaHosts -Force).Attributes = 'Normal' } catch {}
            try {
                [System.IO.File]::WriteAllLines($RutaHosts, [string[]]$lineas, (New-Object System.Text.ASCIIEncoding))
                $ok = $true
            } catch { $err = [string]$_.Exception.Message; Start-Sleep -Milliseconds 400 }
        }
        try { (Get-Item -LiteralPath $RutaHosts -Force).Attributes = 'ReadOnly' } catch {}
        if ($ok -and (Test-Path -LiteralPath $ArchCandados)) {
            $hay = $false; try { $hay = @([System.IO.File]::ReadAllText($ArchCandados) | ConvertFrom-Json | Where-Object { $_ -and $_.Id }).Count -gt 0 } catch {}
            if ($hay) {
                $null = Correr 'icacls.exe' ('"' + $RutaHosts + '" /setowner *S-1-5-18 /Q')
                $null = Correr 'icacls.exe' ('"' + $RutaHosts + '" /inheritance:r /grant:r *S-1-5-18:F *S-1-5-32-544:R *S-1-5-32-545:R *S-1-5-20:R *S-1-5-19:R /Q')
            }
        }
        $null = Correr 'ipconfig.exe' '/flushdns'
        try { $Sync.HostsOk = $ok; $Sync.HostsErr = $err } catch {}
        return $ok
    }
    # Prefijos de subdominio que también se bloquean (ej. es.erome.com, m.sitio.com)
    $PrefijosSub = @('www', 'm', 'es', 'en', 'es-la', 'la', 'pt', 'pt-br', 'de', 'fr', 'it', 'ru', 'nl', 'tr', 'ar', 'www2', 'mobile', 'beta')
    $ReSub = '^(' + ($PrefijosSub -join '|') + ')\.'
    function Dominios-Bloqueados([string]$marca) {
        $r = New-Object System.Collections.ArrayList
        $pat = '^0\.0\.0\.0\s+(\S+)\s+#\s*' + [regex]::Escape($marca) + '\s*$'
        foreach ($l in (Leer-Hosts)) { if ($l -match $pat -and $matches[1] -notmatch $ReSub) { [void]$r.Add($matches[1]) } }
        return , @($r)
    }
    function Bloquear-Dominios($dominios, [string]$marca) {
        $l = New-Object System.Collections.Generic.List[string]
        foreach ($x in (Leer-Hosts)) { $l.Add($x) }
        $ya = Dominios-Bloqueados $marca
        foreach ($d in $dominios) {
            $d = ([string]$d).Trim().ToLower() -replace '^https?://', '' -replace '/.*$', '' -replace '^www\.', ''
            if ($d -notmatch '^[a-z0-9][a-z0-9\.\-]*\.[a-z]{2,}$' -or $ya -contains $d) { continue }
            $l.Add('0.0.0.0 ' + $d + ' # ' + $marca)
            foreach ($p in $PrefijosSub) { $l.Add('0.0.0.0 ' + $p + '.' + $d + ' # ' + $marca) }
        }
        Escribir-Hosts $l
    }
    function Desbloquear-Dominios($dominios, [string]$marca) {
        $quitar = @{}
        foreach ($d in $dominios) { $dl = ([string]$d).ToLower(); $quitar[$dl] = 1; foreach ($p in $PrefijosSub) { $quitar[$p + '.' + $dl] = 1 } }
        $l = @()
        foreach ($x in (Leer-Hosts)) {
            if ($x -match ('^0\.0\.0\.0\s+(\S+)\s+#\s*' + [regex]::Escape($marca) + '\s*$') -and ($null -eq $dominios -or $quitar.ContainsKey($matches[1]))) { continue }
            $l += $x
        }
        Escribir-Hosts $l
    }

    # ---------- Candados (los cuida una tarea de Windows que corre como SYSTEM cada minuto) ----------
    $DirOpt = [System.IO.Path]::Combine($env:ProgramData, 'OptimizadorPC')
    $DirGuardian = [System.IO.Path]::Combine($DirOpt, 'guardian')
    $DirPedidos = [System.IO.Path]::Combine($DirOpt, 'pedidos')
    $ArchCandados = [System.IO.Path]::Combine($DirGuardian, 'candados.json')
    $ArchGuardian = [System.IO.Path]::Combine($DirGuardian, 'guardian.ps1')
    $TareaGuardian = 'OptimizadorPC-Guardian'
$CodigoGuardian = @'
# Guardian del Optimizador: corre como SYSTEM cada minuto.
# Atiende pedidos (crear / quitar candados) y vuelve a bloquear las paginas con candado.
$ErrorActionPreference = 'SilentlyContinue'
$base = [IO.Path]::Combine($env:ProgramData, 'OptimizadorPC')
$dir = [IO.Path]::Combine($base, 'guardian')
$arch = [IO.Path]::Combine($dir, 'candados.json')
$ped = [IO.Path]::Combine($base, 'pedidos')
$hosts = [IO.Path]::Combine($env:windir, 'System32\drivers\etc\hosts')
$utf = New-Object Text.UTF8Encoding($false)
function Hash([string]$sal, [string]$c) { $sha = [Security.Cryptography.SHA256]::Create(); return [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($sal + '|' + $c))).Replace('-', '') }
function Copiar-Lista([string]$cat) {
    # Copia la lista completa a la carpeta protegida (solo suma, nunca saca)
    $origen = [IO.Path]::Combine($base, 'listas\' + $cat + '.txt')
    $dest = [IO.Path]::Combine($dir, 'lista-' + $cat + '.txt')
    if (-not (Test-Path -LiteralPath $origen)) { return $false }
    $set = New-Object 'Collections.Generic.HashSet[string]'
    if (Test-Path -LiteralPath $dest) { foreach ($x in [IO.File]::ReadAllLines($dest)) { if ($x) { [void]$set.Add($x) } } }
    foreach ($x in [IO.File]::ReadAllLines($origen)) { $x = $x.Trim().ToLower(); if ($x -match '^[a-z0-9][a-z0-9\.\-_]*\.[a-z]{2,}$') { [void]$set.Add($x) } }
    [IO.File]::WriteAllLines($dest, [string[]]@($set))
    return $true
}
function Vence($c) { if (-not $c.Hasta) { return $null }; try { return [DateTime]::Parse([string]$c.Hasta, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) } catch { return $null } }
$cand = @()
try { $j = [IO.File]::ReadAllText($arch) | ConvertFrom-Json; $cand = @($j | Where-Object { $_ -and $_.Id }) } catch {}
$ahora = [DateTime]::Now
$cambio = $false
if (Test-Path -LiteralPath $ped) {
    foreach ($f in @(Get-ChildItem -LiteralPath $ped -Filter '*.pedido')) {
        $r = @{ Ok = $false; Msg = '' }
        try {
            $p = [IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json
            if ($p.Tipo -eq 'crear') {
                $doms = @(@($p.Dominios) | ForEach-Object { ([string]$_).Trim().ToLower() } | Where-Object { $_ -match '^[a-z0-9][a-z0-9\.\-]*\.[a-z]{2,}$' } | Select-Object -Unique)
                $n = New-Object PSObject -Property ([ordered]@{ Id = [guid]::NewGuid().ToString('N'); Nombre = [string]$p.Nombre; Categoria = [string]$p.Categoria; Dominios = $doms; Hasta = $null; Sal = $null; Hash = $null; Creado = $ahora.ToString('o') })
                if ([int]$p.Dias -gt 0) { $n.Hasta = $ahora.AddDays([int]$p.Dias).ToString('o') }
                if ([string]$p.Lista -match '^[a-z]+$' -and (Copiar-Lista ([string]$p.Lista))) { $n | Add-Member -NotePropertyName Lista -NotePropertyValue ([string]$p.Lista) -Force }
                if ([string]$p.Dns -match '^[0-9\.,: ]+$') { $n | Add-Member -NotePropertyName Dns -NotePropertyValue ([string]$p.Dns) -Force }
                if ([string]$p.Tg -eq '1') { $n | Add-Member -NotePropertyName Tg -NotePropertyValue '1' -Force }
                if ([string]$p.Clave) { $n.Sal = [guid]::NewGuid().ToString('N'); $n.Hash = Hash $n.Sal ([string]$p.Clave) }
                if ($doms.Count -eq 0 -and -not [string]$p.Dns -and [string]$p.Tg -ne '1') { $r.Msg = 'vacio' }
                elseif (-not $n.Hasta -and -not $n.Hash) { $r.Msg = 'falta' }
                else { $cand += $n; $cambio = $true; $r.Ok = $true; $r.Id = $n.Id }
            } elseif ($p.Tipo -eq 'quitar') {
                $c = @($cand | Where-Object { $_.Id -eq $p.Id })[0]
                $v = $null; if ($c) { $v = Vence $c }
                if (-not $c) { $r.Ok = $true }
                elseif ($v -and $v -gt $ahora) { $r.Msg = 'tiempo' }
                elseif ($c.Hash -and (Hash ([string]$c.Sal) ([string]$p.Clave)) -ne [string]$c.Hash) { $r.Msg = 'clave' }
                else { $cand = @($cand | Where-Object { $_.Id -ne $p.Id }); $cambio = $true; $r.Ok = $true }
            } elseif ($p.Tipo -eq 'sumar') {
                # Agregar paginas a un candado (solo lo hace mas fuerte, no hace falta contrasena)
                $c = @($cand | Where-Object { $_.Id -eq $p.Id })[0]
                if ($c) {
                    $nuevos = @(@($c.Dominios) + @(@($p.Dominios) | ForEach-Object { ([string]$_).Trim().ToLower() } | Where-Object { $_ -match '^[a-z0-9][a-z0-9\.\-]*\.[a-z]{2,}$' }) | Select-Object -Unique)
                    $c.Dominios = $nuevos; $cambio = $true; $r.Ok = $true
                } else { $r.Msg = 'nohay' }
            } elseif ($p.Tipo -eq 'lista') {
                # Sumar (o actualizar) la lista completa de una categoria a un candado
                $c = @($cand | Where-Object { $_.Id -eq $p.Id })[0]
                if ($c -and [string]$p.Lista -match '^[a-z]+$' -and (Copiar-Lista ([string]$p.Lista))) { $c | Add-Member -NotePropertyName Lista -NotePropertyValue ([string]$p.Lista) -Force; $cambio = $true; $r.Ok = $true } else { $r.Msg = 'nohay' }
            } elseif ($p.Tipo -eq 'actualizar') {
                # Solo se acepta un guardian nuevo si no hay ningun candado puesto
                if ($cand.Count -eq 0 -and [string]$p.Codigo) {
                    [IO.File]::WriteAllText([IO.Path]::Combine($dir, 'guardian.ps1'), [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String([string]$p.Codigo)), (New-Object Text.UTF8Encoding($true)))
                    $r.Ok = $true
                } else { $r.Msg = 'activos' }
            } elseif ($p.Tipo -eq 'ping') { $r.Ok = $true }
        } catch { $r.Msg = 'error' }
        $tmp = [IO.Path]::Combine($ped, $f.BaseName + '.tmp')
        [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject $r -Compress), $utf)
        Move-Item -LiteralPath $tmp -Destination ([IO.Path]::Combine($ped, $f.BaseName + '.respuesta')) -Force
        Remove-Item -LiteralPath $f.FullName -Force
    }
}
# Los que ya vencieron y no tienen contrasena se quitan solos
$quedan = @($cand | Where-Object { $v = Vence $_; -not ($v -and $v -le $ahora -and -not $_.Hash) })
if ($quedan.Count -ne $cand.Count) { $cand = $quedan; $cambio = $true }
if ($cambio) {
    $txt = '[]'
    if ($cand.Count -gt 0) { $txt = ConvertTo-Json -InputObject @($cand) -Depth 5 }
    [IO.File]::WriteAllText($arch, $txt, $utf)
}
# Reponer el bloqueo de Telegram (firewall) si algun candado lo tiene trabado
$tgLock = $false
foreach ($c in $cand) { if ([string]$c.Tg -eq '1') { $tgLock = $true } }
if ($tgLock) {
    $hayTg = $false
    try { $hayTg = @(Get-NetFirewallRule -DisplayName 'Optimizador bloqueo: Telegram' -ErrorAction SilentlyContinue).Count -gt 0 } catch {}
    if (-not $hayTg) {
        $ipsTg = @('91.108.4.0/22', '91.108.8.0/22', '91.108.12.0/22', '91.108.16.0/22', '91.108.20.0/22', '91.108.56.0/22', '95.161.64.0/20', '149.154.160.0/20', '185.76.151.0/24', '2001:67c:4e8::/48', '2001:b28:f23d::/48', '2001:b28:f23f::/48', '2a0a:f280::/32')
        try {
            New-NetFirewallRule -DisplayName 'Optimizador bloqueo: Telegram' -Direction Outbound -Action Block -RemoteAddress $ipsTg -Profile Any -ErrorAction SilentlyContinue | Out-Null
            New-NetFirewallRule -DisplayName 'Optimizador bloqueo: Telegram' -Direction Inbound -Action Block -RemoteAddress $ipsTg -Profile Any -ErrorAction SilentlyContinue | Out-Null
        } catch {}
    }
}
# Reponer el DNS si algun candado lo tiene trabado (cada minuto, aunque lo cambien a mano)
$dnsObj = $null
foreach ($c in $cand) { if ([string]$c.Dns) { $dnsObj = [string]$c.Dns } }
if ($dnsObj) {
    $srv = @($dnsObj -split '[,; ]+' | Where-Object { $_ })
    if ($srv.Count -gt 0) {
        foreach ($ad in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) {
            try {
                $cur = @((Get-DnsClientServerAddress -InterfaceIndex $ad.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue).ServerAddresses)
                if (($cur -join ',') -ne ($srv -join ',')) {
                    Set-DnsClientServerAddress -InterfaceIndex $ad.ifIndex -ServerAddresses $srv -ErrorAction SilentlyContinue
                    & ipconfig.exe /flushdns | Out-Null
                }
            } catch {}
        }
    }
}
# Volver a bloquear todo lo que tenga candado
$doms = @{}
$listas = @{}
foreach ($c in $cand) {
    foreach ($d in @($c.Dominios)) { if ($d) { $doms[([string]$d).ToLower()] = 1 } }
    if ([string]$c.Lista) { $listas[[string]$c.Lista] = 1 }
}
$extra = New-Object 'Collections.Generic.List[string]'
foreach ($k in $listas.Keys) { $a = [IO.Path]::Combine($dir, 'lista-' + $k + '.txt'); if (Test-Path -LiteralPath $a) { $extra.AddRange([string[]][IO.File]::ReadAllLines($a)) } }
if ($doms.Count -gt 0 -or $extra.Count -gt 0) {
    $lineas = @(); try { $lineas = @([IO.File]::ReadAllLines($hosts)) } catch {}
    $hay = @{}
    foreach ($l in $lineas) { if ($l -match '^\s*0\.0\.0\.0\s+(\S+)') { $hay[$matches[1].ToLower()] = 1 } }
    $falta = New-Object 'Collections.Generic.List[string]'
    $prefs = @('www', 'm', 'es', 'en', 'es-la', 'la', 'pt', 'pt-br', 'de', 'fr', 'it', 'ru', 'nl', 'tr', 'ar', 'www2', 'mobile', 'beta')
    foreach ($d in $doms.Keys) { $xs = @($d); if ($d.Split('.').Count -eq 2) { foreach ($pf in $prefs) { $xs += ($pf + '.' + $d) } }; foreach ($x in $xs) { if (-not $hay.ContainsKey($x)) { $falta.Add('0.0.0.0 ' + $x + ' # OptimizadorPC') } } }
    foreach ($x in $extra) { if ($x -and -not $hay.ContainsKey($x)) { $hay[$x] = 1; $falta.Add('0.0.0.0 ' + $x + ' # OptimizadorPC-protegida') } }
    if ($falta.Count -gt 0) {
        $todo = New-Object 'Collections.Generic.List[string]'
        foreach ($l in $lineas) { $todo.Add($l) }
        $todo.AddRange($falta)
        for ($i = 0; $i -lt 2; $i++) {
            try {
                (Get-Item -LiteralPath $hosts -Force).Attributes = 'Normal'
                [IO.File]::WriteAllLines($hosts, [string[]]$todo, (New-Object Text.ASCIIEncoding))
                (Get-Item -LiteralPath $hosts -Force).Attributes = 'ReadOnly'
                break
            } catch { & icacls.exe $hosts /reset | Out-Null }
        }
        & ipconfig.exe /flushdns | Out-Null
    }
    # Que los navegadores no se salteen el bloqueo con su propio DNS
    foreach ($k in @(@('HKLM:\SOFTWARE\Policies\Google\Chrome', 'DnsOverHttpsMode', 'off', 'String'), @('HKLM:\SOFTWARE\Policies\Microsoft\Edge', 'DnsOverHttpsMode', 'off', 'String'), @('HKLM:\SOFTWARE\Policies\BraveSoftware\Brave', 'DnsOverHttpsMode', 'off', 'String'), @('HKLM:\SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS', 'Enabled', 0, 'DWord'), @('HKLM:\SOFTWARE\Policies\Mozilla\Firefox\DNSOverHTTPS', 'Locked', 1, 'DWord'))) {
        if (-not (Test-Path $k[0])) { New-Item -Path $k[0] -Force | Out-Null }
        New-ItemProperty -Path $k[0] -Name $k[1] -Value $k[2] -PropertyType $k[3] -Force | Out-Null
    }
}
'@
    function Leer-Candados {
        if (-not (Test-Path -LiteralPath $ArchCandados)) { return , @() }
        try { $j = [System.IO.File]::ReadAllText($ArchCandados) | ConvertFrom-Json; return , @($j | Where-Object { $_ -and $_.Id }) } catch { return , @() }
    }
    function Enviar-Pedido($pedido) {
        [void][System.IO.Directory]::CreateDirectory($DirPedidos)
        $id = [guid]::NewGuid().ToString('N')
        $arch = [System.IO.Path]::Combine($DirPedidos, $id + '.pedido')
        $resp = [System.IO.Path]::Combine($DirPedidos, $id + '.respuesta')
        [System.IO.File]::WriteAllText($arch, (ConvertTo-Json -InputObject $pedido -Depth 4 -Compress), (New-Object System.Text.UTF8Encoding($false)))
        $null = Correr 'schtasks.exe' ('/Run /TN ' + $TareaGuardian)
        for ($i = 0; $i -lt 150; $i++) {
            Start-Sleep -Milliseconds 500
            if (Test-Path -LiteralPath $resp) {
                Start-Sleep -Milliseconds 100
                $r = $null
                try { $r = [System.IO.File]::ReadAllText($resp) | ConvertFrom-Json } catch {}
                Remove-Item -LiteralPath $resp -Force -ErrorAction SilentlyContinue
                return $r
            }
            if ($i -eq 20) { $null = Correr 'schtasks.exe' ('/Run /TN ' + $TareaGuardian) }
        }
        Remove-Item -LiteralPath $arch -Force -ErrorAction SilentlyContinue
        return $null
    }
$CodigoVigia = @'
# Vigia: revisa que las tareas sigan existiendo, las vuelve a crear y las protege.
$ErrorActionPreference = 'SilentlyContinue'
$aqui = Split-Path -Parent $MyInvocation.MyCommand.Path
$cfg = [IO.File]::ReadAllText([IO.Path]::Combine($aqui, 'n.dat')) | ConvertFrom-Json
$yo = [IO.Path]::Combine($aqui, 'v.ps1')
function Proteger([string]$t) {
    $rel = $t.TrimStart('\')
    $k = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache\Tree\' + $rel
    try {
        $sd = New-Object Security.AccessControl.RawSecurityDescriptor('O:SYG:SYD:P(A;;FA;;;SY)(A;;FR;;;BA)')
        $b = New-Object byte[] $sd.BinaryLength
        $sd.GetBinaryForm($b, 0)
        Set-ItemProperty -Path $k -Name 'SD' -Value $b -Type Binary
    } catch {}
    $f = [IO.Path]::Combine($env:windir, 'System32\Tasks\' + $rel)
    & icacls.exe $f /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:R' /Q | Out-Null
}
function Asegurar([string]$t, [string]$script, [int]$min) {
    & schtasks.exe /Query /TN $t 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        & schtasks.exe /Create /TN $t /SC MINUTE /MO $min /RU SYSTEM /RL HIGHEST /F /TR ('powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File ' + $script) 2>$null | Out-Null
    }
    Proteger $t
}
# Si borraron el guardian, se restaura desde la copia
if (-not (Test-Path -LiteralPath ([string]$cfg.Guardian))) {
    $bak = [IO.Path]::Combine($aqui, 'g.bak')
    if (Test-Path -LiteralPath $bak) {
        $d = Split-Path -Parent ([string]$cfg.Guardian)
        [void][IO.Directory]::CreateDirectory($d)
        Copy-Item -LiteralPath $bak -Destination ([string]$cfg.Guardian) -Force
    }
}
    # Archivo hosts blindado: mientras haya candados, solo Windows (SYSTEM) lo puede modificar
    $cj = [IO.Path]::Combine($env:ProgramData, 'OptimizadorPC\guardian\candados.json')
    $hayCand = $false
    try { $hayCand = @([IO.File]::ReadAllText($cj) | ConvertFrom-Json | Where-Object { $_ -and $_.Id }).Count -gt 0 } catch {}
    if ($hayCand) {
        $h = [IO.Path]::Combine($env:windir, 'System32\drivers\etc\hosts')
        & icacls.exe $h /setowner '*S-1-5-18' /Q | Out-Null
        & icacls.exe $h /inheritance:r /grant:r '*S-1-5-18:F' '*S-1-5-32-544:R' '*S-1-5-32-545:R' '*S-1-5-20:R' '*S-1-5-19:R' /Q | Out-Null
    }
Asegurar ([string]$cfg.A) $yo 5
Asegurar ([string]$cfg.B) $yo 5
Asegurar ([string]$cfg.Decoy) ([string]$cfg.Guardian) 1
'@
    # Dos vigías con nombres camuflados elegidos al azar en esta PC: se cuidan entre sí y cuidan al guardián.
    # El programa no guarda ni muestra los nombres (quedan en una carpeta que solo Windows puede leer).
    function Instalar-Vigias {
        $marca = [System.IO.Path]::Combine($DirOpt, 'v.dat')
        if (Test-Path -LiteralPath $marca) { return }
        $carpetas = @('DeviceSync', 'NetworkState', 'AppRepair', 'ShellCache', 'UpdateState', 'StoreCache', 'PolicyState')
        $grupos = @('Maintenance', 'Diagnosis', 'Shell', 'Servicing', 'WindowsUpdate', 'Defrag', 'Registry', 'SettingSync')
        $nombres = @('ConfigSync', 'StateRepair', 'CacheMaintenance', 'PolicyCompact', 'IndexRepair', 'ComponentCheck', 'HealthReport', 'SyncStateMonitor', 'UsageCompact', 'StoreRefresh')
        $rnd = New-Object System.Random
        $vdir = [System.IO.Path]::Combine($env:ProgramData, 'Microsoft\' + $carpetas[$rnd.Next($carpetas.Count)])
        while (Test-Path -LiteralPath $vdir) { $vdir = [System.IO.Path]::Combine($env:ProgramData, 'Microsoft\' + $carpetas[$rnd.Next($carpetas.Count)] + $rnd.Next(2, 9)) }
        $a = '\Microsoft\Windows\' + $grupos[$rnd.Next($grupos.Count)] + '\' + $nombres[$rnd.Next($nombres.Count)]
        do { $b = '\Microsoft\Windows\' + $grupos[$rnd.Next($grupos.Count)] + '\' + $nombres[$rnd.Next($nombres.Count)] } while ($b -eq $a)
        [void][System.IO.Directory]::CreateDirectory($vdir)
        $sinBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($vdir, 'v.ps1'), $CodigoVigia, (New-Object System.Text.UTF8Encoding($true)))
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($vdir, 'g.bak'), $CodigoGuardian, (New-Object System.Text.UTF8Encoding($true)))
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($vdir, 'n.dat'), (ConvertTo-Json -Compress -InputObject @{ A = $a; B = $b; Guardian = $ArchGuardian; Decoy = $TareaGuardian }), $sinBom)
        # Solo Windows (SYSTEM) puede entrar a esa carpeta
        $null = Correr 'icacls.exe' ('"' + $vdir + '" /setowner *S-1-5-18 /T /C /Q')
        $null = Correr 'icacls.exe' ('"' + $vdir + '" /inheritance:r /grant:r *S-1-5-18:(OI)(CI)F /T /C /Q')
        $script = [System.IO.Path]::Combine($vdir, 'v.ps1')
        foreach ($t in @($a, $b)) { $null = Correr 'schtasks.exe' ('/Create /TN "' + $t + '" /SC MINUTE /MO 5 /RU SYSTEM /RL HIGHEST /F /TR "powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File ' + $script + '"') }
        $null = Correr 'schtasks.exe' ('/Run /TN "' + $a + '"')
        [System.IO.File]::WriteAllText($marca, '1')
        $a = $null; $b = $null; $vdir = $null
    }
    function Instalar-Guardian {
        if (-not (Test-Path -LiteralPath $ArchGuardian)) {
            [void][System.IO.Directory]::CreateDirectory($DirGuardian)
            [System.IO.File]::WriteAllText($ArchGuardian, $CodigoGuardian, (New-Object System.Text.UTF8Encoding($true)))
            if (-not (Test-Path -LiteralPath $ArchCandados)) { [System.IO.File]::WriteAllText($ArchCandados, '[]') }
            # Solo Windows (SYSTEM) puede cambiar esta carpeta: ni el programa ni un administrador la pueden tocar directamente
            $null = Correr 'icacls.exe' ('"' + $DirGuardian + '" /setowner *S-1-5-18 /T /C /Q')
            $null = Correr 'icacls.exe' ('"' + $DirGuardian + '" /inheritance:r /grant:r *S-1-5-18:(OI)(CI)F *S-1-5-32-544:(OI)(CI)RX *S-1-5-32-545:(OI)(CI)RX /T /C /Q')
        }
        [void][System.IO.Directory]::CreateDirectory($DirPedidos)
        $q = (Correr 'schtasks.exe' ('/Query /TN ' + $TareaGuardian)) -join ' '
        if ($q -notmatch [regex]::Escape($TareaGuardian)) {
            $null = Correr 'schtasks.exe' ('/Create /TN ' + $TareaGuardian + ' /SC MINUTE /MO 1 /RU SYSTEM /RL HIGHEST /F /TR "powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File ' + $ArchGuardian + '"')
        }
        Instalar-Vigias
        # Si el guardián cambió en una versión nueva, se actualiza (solo se puede cuando no hay candados puestos)
        $actual = ''; try { $actual = [System.IO.File]::ReadAllText($ArchGuardian) } catch {}
        if (($actual -replace "`r", '') -ne ($CodigoGuardian -replace "`r", '') -and @(Leer-Candados).Count -eq 0) {
            $null = Enviar-Pedido @{ Tipo = 'actualizar'; Codigo = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($CodigoGuardian)) }
        }
    }

    # ---------- Listas completas (StevenBlack): adultos y apuestas ----------
    $DirListas = [System.IO.Path]::Combine($DirOpt, 'listas')
    $UrlListas = @{ adultos = 'https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/porn-only/hosts'; apuestas = 'https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/gambling-only/hosts' }
    function Leer-ListaGrande([string]$cat) {
        $a = [System.IO.Path]::Combine($DirListas, $cat + '.txt')
        if (-not (Test-Path -LiteralPath $a)) { return , @() }
        return , @([System.IO.File]::ReadAllLines($a) | Where-Object { $_ })
    }
    # Baja la lista (o usa la guardada si tiene menos de 7 días). Devuelve si hay lista para usar.
    function Bajar-ListaGrande([string]$cat) {
        $a = [System.IO.Path]::Combine($DirListas, $cat + '.txt')
        if ((Test-Path -LiteralPath $a) -and ((Get-Date) - (Get-Item -LiteralPath $a).LastWriteTime).TotalDays -lt 7) { return $true }
        # Se prueban varios lugares de descarga: si GitHub falla, se usa un espejo (jsDelivr)
        $urls = @($UrlListas[$cat], ($UrlListas[$cat] -replace 'https://raw\.githubusercontent\.com/StevenBlack/hosts/master/', 'https://cdn.jsdelivr.net/gh/StevenBlack/hosts@master/'))
        foreach ($url in $urls) {
            try {
                [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                $wc = New-Object System.Net.WebClient
                $wc.Headers.Add('User-Agent', 'Mozilla/5.0')
                $txt = $wc.DownloadString($url)
                $doms = New-Object 'System.Collections.Generic.HashSet[string]'
                foreach ($l in ($txt -split "`n")) {
                    if ($l -match '^\s*0\.0\.0\.0\s+([A-Za-z0-9][A-Za-z0-9\.\-_]*\.[A-Za-z]{2,})\s*(#.*)?$') { [void]$doms.Add($matches[1].ToLower()) }
                }
                if ($doms.Count -lt 500) { continue }
                [void][System.IO.Directory]::CreateDirectory($DirListas)
                [System.IO.File]::WriteAllLines($a, [string[]]@($doms))
                return $true
            } catch { }
        }
        return (Test-Path -LiteralPath $a)
    }
    # Recordar qué versión de la lista completa ya se le pasó al guardián
    function Marcar-ListaSincronizada([string]$cat) { try { [System.IO.File]::WriteAllText([System.IO.Path]::Combine($DirListas, $cat + '.sync'), (Get-Date).ToString('o')) } catch {} }
    function Lista-SinSincronizar([string]$cat) {
        $a = [System.IO.Path]::Combine($DirListas, $cat + '.txt'); $m = [System.IO.Path]::Combine($DirListas, $cat + '.sync')
        if (-not (Test-Path -LiteralPath $a)) { return $false }
        if (-not (Test-Path -LiteralPath $m)) { return $true }
        return ((Get-Item -LiteralPath $a).LastWriteTime -gt (Get-Item -LiteralPath $m).LastWriteTime)
    }
    # Bloquear o desbloquear miles de páginas de una vez (rápido)
    function Bloquear-Lista($dominios, [string]$marca) {
        $lineas = @(Leer-Hosts)
        $hay = New-Object 'System.Collections.Generic.HashSet[string]'
        foreach ($l in $lineas) { if ($l -match '^\s*0\.0\.0\.0\s+(\S+)') { [void]$hay.Add($matches[1].ToLower()) } }
        $todo = New-Object 'System.Collections.Generic.List[string]'
        foreach ($l in $lineas) { $todo.Add($l) }
        $n = 0
        foreach ($d in $dominios) { if ($d -and $hay.Add([string]$d)) { $todo.Add('0.0.0.0 ' + $d + ' # ' + $marca); $n++ } }
        if ($n -gt 0) { Escribir-Hosts $todo }
        return $n
    }
    function Desbloquear-Lista([string]$marca) {
        $pat = '#\s*' + [regex]::Escape($marca) + '\s*$'
        $l = New-Object 'System.Collections.Generic.List[string]'
        foreach ($x in (Leer-Hosts)) { if ($x -notmatch $pat) { $l.Add($x) } }
        Escribir-Hosts $l
    }
    function Contar-Lista([string]$marca) {
        $pat = '#\s*' + [regex]::Escape($marca) + '\s*$'
        if ($marca -ne 'OptimizadorPC') { $pat = '#\s*(' + [regex]::Escape($marca) + '|OptimizadorPC-protegida)\s*$' }
        $n = 0; foreach ($x in (Leer-Hosts)) { if ($x -match $pat) { $n++ } }
        return $n
    }

    function Libre-C { try { return (New-Object System.IO.DriveInfo 'C').AvailableFreeSpace } catch { return 0 } }
}
. $Ayudantes


# ==========================================================
#   TAREAS (se hacen en segundo plano: la ventana nunca se traba)
# ==========================================================

# Datos que usan tanto la ventana como las tareas
$Comunes = {
$Notas = @{
    energia = 'La PC usa toda su potencia. Gasta un poco más de luz o batería.'
    visual = 'Se nota del todo al cerrar sesión o reiniciar.'
    transp = 'Se nota al instante.'
    fondoapps = 'Las apps de la tienda de Windows dejan de trabajar cuando no las usás.'
    gamemode = 'Windows le da prioridad al juego que tengas abierto.'
    dvr = 'Windows deja de grabar los juegos por atrás: más FPS.'
    mouse = 'El mouse se mueve igual sin importar la velocidad: mejor para apuntar.'
    hags = 'Hace falta reiniciar la PC. Funciona con placas de video modernas.'
    ventana = 'Los juegos en ventana o sin bordes andan más fluidos.'
    nagle = 'Menos demora en juegos online. Se nota al reiniciar la PC.'
    toast = 'No te aparecen avisos de Windows mientras trabajás o jugás.'
    clip = 'Apretá Windows + V para ver todo lo que copiaste.'
    inicio = 'La PC prende más rápido. Si alguna vez anda rara al prender, usá "Reiniciar" en vez de "Apagar".'
    telemetria = 'Windows manda lo mínimo posible de datos de uso a Microsoft.'
    anuncios = 'Las apps no usan tu número de publicidad para mostrarte anuncios.'
    sugerencias = 'Sin "sugerencias" ni apps que se instalan solas en el menú Inicio.'
    actividad = 'Windows no guarda ni sube la lista de lo que hacés.'
    busquedaweb = 'Buscar en el menú Inicio solo busca en tu PC, sin resultados de internet. Se nota al reiniciar.'
    doh = 'Los navegadores no pueden saltearse los bloqueos usando su propio DNS.'
    respuesta = 'El programa que tenés adelante recibe más procesador.'
    nucleos = 'Todos los núcleos del procesador quedan despiertos: responde al instante.'
    throttling = 'Windows deja de frenar a los programas para ahorrar energía.'
    menus = 'Los menús se abren al instante.'
    arranqueapps = 'Se nota la próxima vez que prendas la PC.'
    cierre = 'Se nota la próxima vez que apagues la PC.'
    mmcss = 'Los juegos reciben más prioridad de procesador y placa de video.'
    red = 'Internet ya no se frena cuando hay juegos o videos abiertos. Se nota al reiniciar.'
    timer = 'Windows usa un reloj más preciso para los juegos. Se nota al reiniciar.'
    pantallacompleta = 'Los juegos en pantalla completa toman el control total de la pantalla.'
    vbs = 'Reiniciá la PC para que se note. Si preferís máxima seguridad, dejalo apagado.'
    usb = 'Se nota al reiniciar la PC.'
    redahorro = 'Se nota al reiniciar la PC.'
    entrega = 'Windows baja sus actualizaciones solo de Microsoft, sin compartirlas.'
    edge = 'Se nota la próxima vez que prendas la PC.'
    widgets = 'Se nota del todo al reiniciar la PC.'
    # ----- Windows 11 -----
    w_defender = 'Defender deja de subir archivos de ejemplo a Microsoft.'
    w_ubic = 'Windows y las apps dejan de usar tu ubicación.'
    w_finddev = 'Windows deja de rastrear dónde está la PC.'
    w_tipsbloqueo = 'Saca los textos y sugerencias de la pantalla de bloqueo.'
    w_ads365 = 'Saca la publicidad de Office en la pantalla de Configuración.'
    w_homeconfig = 'Configuración abre directo en la lista, sin la portada con avisos.'
    w_recall = 'Windows deja de sacar capturas de lo que hacés para su memoria con IA.'
    w_aisvc = 'El componente de IA de Windows no se inicia solo.'
    w_officecop = 'Saca Copilot de Word, Excel y los demás de Office.'
    w_paintai = 'Saca las funciones de IA del Paint.'
    w_notepadai = 'Saca las funciones de IA del Bloc de notas.'
    w_edgeai = 'Saca las funciones de IA del navegador Edge.'
    w_chromeai = 'Saca las funciones de IA del navegador Chrome.'
    w_bing = 'El buscador del menú Inicio no muestra resultados web ni Copilot.'
    w_cloudsearch = 'El buscador no usa archivos de tu cuenta en la nube.'
    w_storesug = 'El buscador no sugiere apps de la Microsoft Store.'
    w_webview = 'El menú Inicio no carga contenido web extra.'
    w_startrec = 'Saca la lista de archivos y apps recomendados del menú Inicio.'
    w_startphone = 'Saca el panel del celular del menú Inicio.'
    w_startuser = 'No muestra tu nombre y correo abajo del menú Inicio.'
    w_tbizq = 'Pone los iconos de la barra de tareas a la izquierda, como Windows 10.'
    w_taskview = 'Saca el botón de vista de tareas de la barra.'
    w_endtask = 'Agrega "Finalizar tarea" al tocar con el botón derecho en la barra.'
    w_lastactive = 'Al tocar un icono agrupado, abre directo la última ventana que usaste.'
    w_ext = 'Ves el final de los archivos (.jpg, .pdf, .exe): más seguro contra engaños.'
    w_ocultos = 'El Explorador muestra los archivos y carpetas ocultos.'
    w_home = 'Saca la sección Inicio del panel izquierdo del Explorador.'
    w_gallery = 'Saca la Galería del panel izquierdo del Explorador.'
    w_onedrive = 'Saca el acceso a OneDrive del panel izquierdo (no lo desinstala).'
    w_preload = 'Windows no deja el Explorador cargado de antemano (ahorra memoria).'
    w_menuclasico = 'Vuelve el menú del botón derecho de Windows 10, sin "Mostrar más opciones".'
    w_storagesense = 'Windows no borra archivos solo para liberar espacio.'
    w_startupdelay = 'Los programas de inicio arrancan sin la espera que mete Windows.'
    w_lockscreen = 'Al prender, va directo a la clave sin la pantalla previa.'
    w_standbynet = 'La PC no usa internet mientras está suspendida (ahorra batería).'
    w_gamebar = 'Evita que el control abra la Game Bar y corta sus avisos. Para que no abra con Win+G, sacá la app "Barra de juegos de Xbox" en Herramientas > Apps de Windows.'
    w_updasap = 'Windows espera un poco antes de instalar actualizaciones nuevas.'
    w_noreboot = 'Windows no reinicia la PC por su cuenta mientras la estás usando.'
    w_nodrivers = 'Windows no baja drivers nuevos automáticamente (los ponés vos).'
    w_noautoapp = 'Windows no instala solo las apps que sugiere el fabricante.'
    w_bitlocker = 'Evita que Windows cifre el disco solo. OJO: baja algo de seguridad.'
    w_nosnap = 'Las ventanas no se acomodan solas al arrastrarlas a los bordes.'
    w_nosnapassist = 'No sugiere llenar el resto de la pantalla con otras ventanas.'
    w_nosnaplayout = 'Saca los diseños que aparecen al pasar por el botón de maximizar.'
    w_altab = 'Alt+Tab muestra solo ventanas, no las pestañas del navegador.'
    w_brave = 'Saca funciones de más del navegador Brave (si lo tenés).'
}
$NombresAjustes = @{
    energia = 'Máximo rendimiento'; visual = 'Efectos visuales al mínimo'; transp = 'Sin transparencias'; fondoapps = 'Apps en segundo plano apagadas'
    gamemode = 'Modo juego de Windows'; dvr = 'Grabación de fondo apagada'; mouse = 'Mouse sin aceleración'; hags = 'Programación de GPU'
    ventana = 'Optimización para juegos en ventana'; nagle = 'Menos lag en juegos online'; toast = 'No molestar'; clip = 'Historial del portapapeles'
    inicio = 'Inicio rápido'; telemetria = 'Envío de datos al mínimo'; anuncios = 'Publicidad personalizada apagada'; sugerencias = 'Sin sugerencias ni anuncios de Windows'
    actividad = 'Historial de actividad apagado'; busquedaweb = 'Búsqueda sin internet en el menú Inicio'; doh = 'Bloqueos que no se pueden saltear'
    respuesta = 'Prioridad al programa que estás usando'; nucleos = 'Todos los núcleos siempre activos'; throttling = 'Sin frenos de energía'; menus = 'Menús instantáneos'
    arranqueapps = 'Programas de inicio sin espera'; cierre = 'Apagado y cierre más rápidos'; mmcss = 'Prioridad máxima para juegos'; red = 'Red sin límites en juegos'
    timer = 'Temporizador de alta precisión'; pantallacompleta = 'Pantalla completa real'; vbs = 'Aislamiento del núcleo apagado'
    usb = 'USB sin ahorro de energía'; redahorro = 'Placa de red sin ahorro de energía'; entrega = 'Sin compartir actualizaciones'; edge = 'Edge sin quedarse abierto por atrás'; widgets = 'Sin widgets ni Copilot'
    # ----- Windows 11 -----
    w_defender = 'No enviar muestras a Microsoft Defender'
    w_ubic = 'Ubicación apagada'
    w_finddev = '"Encontrar mi dispositivo" apagado'
    w_tipsbloqueo = 'Sin datos curiosos en la pantalla de bloqueo'
    w_ads365 = 'Sin anuncios de Microsoft 365 en Configuración'
    w_homeconfig = 'Sin página de Inicio en Configuración'
    w_recall = 'Windows Recall apagado'
    w_aisvc = 'Servicio de IA sin arrancar solo'
    w_officecop = 'Copilot de Office apagado'
    w_paintai = 'IA de Paint apagada'
    w_notepadai = 'IA del Bloc de notas apagada'
    w_edgeai = 'IA de Edge apagada'
    w_chromeai = 'IA de Chrome apagada'
    w_bing = 'Buscador del Inicio sin internet (Bing)'
    w_cloudsearch = 'Buscar sin tu cuenta de Microsoft'
    w_storesug = 'Sin sugerencias de la Tienda al buscar'
    w_webview = 'Menú Inicio más liviano'
    w_startrec = 'Sin "Recomendado" en el Inicio'
    w_startphone = 'Sin Phone Link en el Inicio'
    w_startuser = 'Ocultar tu cuenta en el Inicio'
    w_tbizq = 'Botones de la barra a la izquierda'
    w_taskview = 'Sin botón "Vista de tareas"'
    w_endtask = '"Finalizar tarea" con clic derecho'
    w_lastactive = 'Clic en el icono abre la última ventana'
    w_ext = 'Mostrar extensiones de archivos'
    w_ocultos = 'Mostrar archivos ocultos'
    w_home = 'Sin "Inicio" en el Explorador'
    w_gallery = 'Sin "Galería" en el Explorador'
    w_onedrive = 'Sin OneDrive en el Explorador'
    w_preload = 'Explorador sin precargar'
    w_menuclasico = 'Menú clic derecho clásico (completo)'
    w_storagesense = 'Sensor de almacenamiento apagado'
    w_startupdelay = 'Programas de inicio sin demora'
    w_lockscreen = 'Sin pantalla de bloqueo'
    w_standbynet = 'Sin internet en suspensión'
    w_gamebar = 'Game Bar: menos intromisión'
    w_updasap = 'No instalar updates apenas salen'
    w_noreboot = 'No reiniciar solo por updates'
    w_nodrivers = 'Windows Update sin drivers'
    w_noautoapp = 'Sin apps de fabricante automáticas'
    w_bitlocker = 'Sin cifrado automático BitLocker'
    w_nosnap = 'Sin acomodo automático de ventanas'
    w_nosnapassist = 'Sin sugerencia de acomodo'
    w_nosnaplayout = 'Sin diseños de acomodo'
    w_altab = 'Alt+Tab sin pestañas de Edge'
    w_brave = 'Brave sin extras'
}
$AjustesFinos = @('respuesta', 'nucleos', 'throttling', 'menus', 'arranqueapps', 'cierre', 'mmcss', 'red', 'timer', 'pantallacompleta', 'vbs', 'hags', 'nagle', 'usb', 'redahorro') + @('w_defender', 'w_ubic', 'w_finddev', 'w_tipsbloqueo', 'w_ads365', 'w_homeconfig', 'w_recall', 'w_aisvc', 'w_officecop', 'w_paintai', 'w_notepadai', 'w_edgeai', 'w_chromeai', 'w_bing', 'w_cloudsearch', 'w_storesug', 'w_webview', 'w_startrec', 'w_startphone', 'w_startuser', 'w_tbizq', 'w_taskview', 'w_endtask', 'w_lastactive', 'w_ext', 'w_ocultos', 'w_home', 'w_gallery', 'w_onedrive', 'w_preload', 'w_menuclasico', 'w_storagesense', 'w_startupdelay', 'w_lockscreen', 'w_standbynet', 'w_gamebar', 'w_updasap', 'w_noreboot', 'w_nodrivers', 'w_noautoapp', 'w_bitlocker', 'w_nosnap', 'w_nosnapassist', 'w_nosnaplayout', 'w_altab', 'w_brave')
$ServiciosLista = @(
    @{ N = 'DiagTrack'; T = 'Envío de datos de uso a Microsoft'; D = 'Manda información de cómo usás la PC.' }
    @{ N = 'dmwappushservice'; T = 'Mensajes de datos de Microsoft'; D = 'Ayuda al envío de datos. Casi nadie lo necesita.' }
    @{ N = 'Fax'; T = 'Fax'; D = 'Para mandar faxes desde la PC.' }
    @{ N = 'RetailDemo'; T = 'Modo demostración de tienda'; D = 'Solo se usa en las PC de exhibición.' }
    @{ N = 'MapsBroker'; T = 'Mapas sin conexión'; D = 'Descarga mapas para la app Mapas.' }
    @{ N = 'lfsvc'; T = 'Ubicación'; D = 'Le dice a las apps dónde estás.'; Ojo = 'el clima y los mapas no van a saber tu ubicación' }
    @{ N = 'WerSvc'; T = 'Informes de errores'; D = 'Manda a Microsoft los errores de los programas.' }
    @{ N = 'WMPNetworkSvc'; T = 'Compartir música del Reproductor'; D = 'Comparte la biblioteca del Reproductor de Windows Media en la red.' }
    @{ N = 'RemoteRegistry'; T = 'Registro remoto'; D = 'Permite cambiar la configuración desde otra PC. Más seguro apagado.' }
    @{ N = 'Spooler'; T = 'Impresoras'; D = 'Necesario para imprimir.'; Ojo = 'si tenés impresora, NO lo apagues' }
    @{ N = 'PhoneSvc'; T = 'Teléfono'; D = 'Para llamadas desde la PC con un celular vinculado.' }
    @{ N = 'TabletInputService'; T = 'Teclado táctil y escritura a mano'; D = 'Solo hace falta en pantallas táctiles.'; Ojo = 'si tu pantalla es táctil, dejalo' }
    @{ N = 'XblAuthManager'; T = 'Xbox Live (inicio de sesión)'; D = 'Para juegos de Xbox y Game Pass.'; Ojo = 'si usás Game Pass o la app Xbox, dejalo' }
    @{ N = 'XblGameSave'; T = 'Xbox Live (partidas guardadas)'; D = 'Guarda partidas de Xbox en la nube.'; Ojo = 'si usás Game Pass o la app Xbox, dejalo' }
    @{ N = 'XboxNetApiSvc'; T = 'Xbox Live (red)'; D = 'Red para juegos de Xbox.'; Ojo = 'si usás Game Pass o la app Xbox, dejalo' }
)
$AppsWindows = @(
    @{ P = 'Microsoft.BingNews'; N = 'Noticias' }
    @{ P = 'Microsoft.BingWeather'; N = 'El tiempo' }
    @{ P = 'Microsoft.BingSearch'; N = 'Búsqueda de Bing' }
    @{ P = 'Microsoft.GetHelp'; N = 'Obtener ayuda' }
    @{ P = 'Microsoft.Getstarted'; N = 'Sugerencias / Primeros pasos' }
    @{ P = 'Microsoft.Microsoft3DViewer'; N = 'Visor 3D' }
    @{ P = 'Microsoft.MicrosoftSolitaireCollection'; N = 'Solitario' }
    @{ P = 'Microsoft.MicrosoftOfficeHub'; N = 'Microsoft 365 (Office)' }
    @{ P = 'Microsoft.People'; N = 'Contactos' }
    @{ P = 'Microsoft.SkypeApp'; N = 'Skype' }
    @{ P = 'Microsoft.Todos'; N = 'Microsoft To Do' }
    @{ P = 'Microsoft.WindowsFeedbackHub'; N = 'Centro de opiniones' }
    @{ P = 'Microsoft.WindowsMaps'; N = 'Mapas' }
    @{ P = 'Microsoft.ZuneVideo'; N = 'Películas y TV' }
    @{ P = 'Microsoft.YourPhone'; N = 'Vincular al teléfono'; Ojo = 'si usás el celular con la PC, dejala' }
    @{ P = 'Clipchamp.Clipchamp'; N = 'Clipchamp (editor de video)' }
    @{ P = 'MicrosoftTeams'; N = 'Teams (personal)' }
    @{ P = 'MSTeams'; N = 'Teams' ; Ojo = 'si lo usás para trabajar o estudiar, dejalo' }
    @{ P = 'Microsoft.549981C3F5F10'; N = 'Cortana' }
    @{ P = 'Microsoft.Copilot'; N = 'Copilot' }
    @{ P = 'Microsoft.OutlookForWindows'; N = 'Outlook (nuevo)'; Ojo = 'si lo usás para el mail, dejalo' }
    @{ P = 'Microsoft.PowerAutomateDesktop'; N = 'Power Automate' }
    @{ P = 'Microsoft.MixedReality.Portal'; N = 'Portal de realidad mixta' }
    @{ P = 'Microsoft.XboxApp'; N = 'Xbox (vieja)'; Ojo = 'si usás Game Pass, dejala' }
    @{ P = 'Microsoft.GamingApp'; N = 'Xbox'; Ojo = 'si usás Game Pass, dejala' }
    @{ P = 'Microsoft.XboxGamingOverlay'; N = 'Barra de juegos de Xbox'; Ojo = 'sirve para grabar y para el modo juego de Windows' }
    # ----- extra de Win11Debloat -----
    @{ P = 'Microsoft.3DBuilder'; N = '3D Builder' }
    @{ P = 'Microsoft.BingFinance'; N = 'Finanzas (Bing)' }
    @{ P = 'Microsoft.BingFoodAndDrink'; N = 'Comida y bebida (Bing)' }
    @{ P = 'Microsoft.BingHealthAndFitness'; N = 'Salud y estado fisico (Bing)' }
    @{ P = 'Microsoft.BingSports'; N = 'Deportes (Bing)' }
    @{ P = 'Microsoft.BingTranslator'; N = 'Traductor (Bing)' }
    @{ P = 'Microsoft.BingTravel'; N = 'Viajes (Bing)' }
    @{ P = 'Microsoft.Windows.AIHub'; N = 'Centro de IA' }
    @{ P = 'Microsoft.PCManager'; N = 'PC Manager' }
    @{ P = 'Microsoft.Messaging'; N = 'Mensajes' }
    @{ P = 'Microsoft.MicrosoftJournal'; N = 'Journal' }
    @{ P = 'Microsoft.MicrosoftPowerBIForWindows'; N = 'Power BI' }
    @{ P = 'Microsoft.MicrosoftStickyNotes'; N = 'Notas rapidas' }
    @{ P = 'Microsoft.NetworkSpeedTest'; N = 'Test de velocidad de red' }
    @{ P = 'Microsoft.Office.OneNote'; N = 'OneNote' }
    @{ P = 'Microsoft.Office.Sway'; N = 'Sway' }
    @{ P = 'Microsoft.OneConnect'; N = 'Planes moviles' }
    @{ P = 'Microsoft.Print3D'; N = 'Imprimir en 3D' }
    @{ P = 'Microsoft.Windows.DevHome'; N = 'Dev Home' }
    @{ P = 'Microsoft.WindowsAlarms'; N = 'Alarmas y reloj' }
    @{ P = 'Microsoft.WindowsSoundRecorder'; N = 'Grabadora de voz' }
    @{ P = 'MicrosoftCorporationII.MicrosoftFamily'; N = 'Microsoft Family' }
    @{ P = 'MicrosoftCorporationII.QuickAssist'; N = 'Asistencia rapida' }
    @{ P = 'ACGMediaPlayer'; N = 'ACGMedia Player' }
    @{ P = 'ActiproSoftwareLLC'; N = 'Actipro Software LLC' }
    @{ P = 'AdobeSystemsIncorporated.AdobePhotoshopExpress'; N = 'Photoshop Express'; Ojo = 'si la usás, dejala' }
    @{ P = 'Amazon.com.Amazon'; N = 'Amazon'; Ojo = 'si la usás, dejala' }
    @{ P = 'AmazonVideo.PrimeVideo'; N = 'Prime Video'; Ojo = 'si la usás, dejala' }
    @{ P = 'Asphalt8Airborne'; N = 'Asphalt8Airborne' }
    @{ P = 'AutodeskSketchBook'; N = 'SketchBook'; Ojo = 'si la usás, dejala' }
    @{ P = 'CaesarsSlotsFreeCasino'; N = 'Caesars Slots Free Casino' }
    @{ P = 'COOKINGFEVER'; N = 'COOKINGFEVER' }
    @{ P = 'CyberLinkMediaSuiteEssentials'; N = 'Cyber Link Media Suite Essentials' }
    @{ P = 'DisneyMagicKingdoms'; N = 'Disney Magic Kingdoms' }
    @{ P = 'Disney.37853FC22B2CE'; N = '37853FC22B2CE' }
    @{ P = 'DrawboardPDF'; N = 'Drawboard PDF'; Ojo = 'si la usás, dejala' }
    @{ P = 'Duolingo-LearnLanguagesforFree'; N = 'Duolingo'; Ojo = 'si la usás, dejala' }
    @{ P = 'FACEBOOK.FACEBOOK'; N = 'Facebook'; Ojo = 'si la usás, dejala' }
    @{ P = 'FarmVille2CountryEscape'; N = 'Farm Ville2Country Escape' }
    @{ P = 'Flipboard'; N = 'Flipboard'; Ojo = 'si la usás, dejala' }
    @{ P = 'HiddenCity'; N = 'Hidden City' }
    @{ P = 'HULULLC.HULUPLUS'; N = 'Hulu'; Ojo = 'si la usás, dejala' }
    @{ P = 'iHeartRadio'; N = 'iHeartRadio'; Ojo = 'si la usás, dejala' }
    @{ P = 'Facebook.Instagram'; N = 'Instagram'; Ojo = 'si la usás, dejala' }
    @{ P = 'king.com.BubbleWitch3Saga'; N = 'Bubble Witch3Saga' }
    @{ P = 'king.com.CandyCrushSaga'; N = 'Candy Crush Saga' }
    @{ P = 'king.com.CandyCrushSodaSaga'; N = 'Candy Crush Soda Saga' }
    @{ P = 'LinkedInforWindows'; N = 'LinkedIn'; Ojo = 'si la usás, dejala' }
    @{ P = 'MarchofEmpires'; N = 'Marchof Empires' }
    @{ P = '4DF9E0F8.Netflix'; N = 'Netflix'; Ojo = 'si la usás, dejala' }
    @{ P = 'NYTCrossword'; N = 'NYTCrossword' }
    @{ P = 'OneCalendar'; N = 'OneCalendar'; Ojo = 'si la usás, dejala' }
    @{ P = 'PandoraMediaInc'; N = 'Pandora Media Inc' }
    @{ P = 'PhototasticCollage'; N = 'Phototastic Collage' }
    @{ P = 'PicsArt-PhotoStudio'; N = 'Pics Art-Photo Studio' }
    @{ P = 'PolarrPhotoEditorAcademicEdition'; N = 'Polarr Photo Editor Academic Edition' }
    @{ P = 'flaregamesGmbH.RoyalRevolt'; N = 'Royal Revolt' }
    @{ P = 'Sidia.LiveWallpaper'; N = 'Live Wallpaper' }
    @{ P = 'SlingTV'; N = 'Sling TV'; Ojo = 'si la usás, dejala' }
    @{ P = 'SpotifyAB.SpotifyMusic'; N = 'Spotify'; Ojo = 'si la usás, dejala' }
    @{ P = 'BytedancePte.Ltd.TikTok'; N = 'TikTok'; Ojo = 'si la usás, dejala' }
    @{ P = 'TuneInRadio'; N = 'TuneIn Radio'; Ojo = 'si la usás, dejala' }
    @{ P = 'WinZipUniversal'; N = 'WinZip'; Ojo = 'si la usás, dejala' }
)
$CatsLimpieza = @(
    @{ K = 'temp'; N = 'Archivos temporales de Windows y programas'; Dirs = @($env:TEMP, "$env:windir\Temp"); M = $true }
    @{ K = 'wu'; N = 'Restos de actualizaciones de Windows'; Dirs = @("$env:windir\SoftwareDistribution\Download"); M = $true }
    @{ K = 'miniaturas'; N = 'Caché de miniaturas de fotos y videos'; Dirs = @("$env:LOCALAPPDATA\Microsoft\Windows\Explorer"); Filtro = 'thumbcache_*.db'; M = $true }
    @{ K = 'shaders'; N = 'Caché de gráficos de juegos (se vuelve a armar sola)'; Dirs = @("$env:LOCALAPPDATA\D3DSCache", "$env:LOCALAPPDATA\NVIDIA\DXCache", "$env:LOCALAPPDATA\NVIDIA\GLCache", "$env:LOCALAPPDATA\AMD\DxCache", "$env:LOCALAPPDATA\AMD\GLCache"); M = $true }
    @{ K = 'errores'; N = 'Informes de errores y fallas viejas'; Dirs = @("$env:ProgramData\Microsoft\Windows\WER\ReportArchive", "$env:ProgramData\Microsoft\Windows\WER\ReportQueue", "$env:LOCALAPPDATA\CrashDumps"); M = $true }
    @{ K = 'chrome'; N = 'Caché de Chrome'; Dirs = @("$env:LOCALAPPDATA\Google\Chrome\User Data\*\Cache\Cache_Data", "$env:LOCALAPPDATA\Google\Chrome\User Data\*\Code Cache", "$env:LOCALAPPDATA\Google\Chrome\User Data\*\GPUCache"); M = $true; Proc = 'chrome' }
    @{ K = 'edge'; N = 'Caché de Edge'; Dirs = @("$env:LOCALAPPDATA\Microsoft\Edge\User Data\*\Cache\Cache_Data", "$env:LOCALAPPDATA\Microsoft\Edge\User Data\*\Code Cache", "$env:LOCALAPPDATA\Microsoft\Edge\User Data\*\GPUCache"); M = $true; Proc = 'msedge' }
    @{ K = 'brave'; N = 'Caché de Brave'; Dirs = @("$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data\*\Cache\Cache_Data", "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data\*\Code Cache"); M = $true; Proc = 'brave' }
    @{ K = 'opera'; N = 'Caché de Opera / Opera GX'; Dirs = @("$env:LOCALAPPDATA\Opera Software\Opera Stable\Cache\Cache_Data", "$env:LOCALAPPDATA\Opera Software\Opera GX Stable\Cache\Cache_Data"); M = $true; Proc = 'opera' }
    @{ K = 'firefox'; N = 'Caché de Firefox'; Dirs = @("$env:LOCALAPPDATA\Mozilla\Firefox\Profiles\*\cache2"); M = $true; Proc = 'firefox' }
    @{ K = 'discord'; N = 'Caché de Discord'; Dirs = @("$env:APPDATA\discord\Cache\Cache_Data", "$env:APPDATA\discord\Code Cache", "$env:APPDATA\discord\GPUCache"); M = $true; Proc = 'discord' }
    @{ K = 'papelera'; N = 'Papelera de reciclaje (se borra para siempre)'; Papelera = $true; M = $false }
    @{ K = 'dism'; N = 'Componentes viejos de Windows (tarda 5 a 15 minutos)'; Dism = $true; M = $false }
)
function Resolver-Dirs($dirs) {
    $r = @()
    foreach ($d in $dirs) {
        if ($d -match '\*') { foreach ($x in @(Resolve-Path -Path $d -ErrorAction SilentlyContinue)) { $r += $x.ProviderPath } }
        elseif ([System.IO.Directory]::Exists($d)) { $r += $d }
    }
    return , $r
}

$SistemaProc = 'system|idle|registry|smss|csrss|wininit|winlogon|services|lsass|svchost|dwm|explorer|fontdrvhost|sihost|ctfmon|taskhostw|runtimebroker|searchhost|startmenuexperiencehost|shellexperiencehost|textinputhost|msmpeng|securityhealthservice|audiodg|spoolsv|memory compression|wudfhost|dllhost|conhost|lsaiso|nissrv|powershell|smartscreen|applicationframehost|searchindexer|wmiprvse|sgrmbroker|mpdefendercoreservice'
$RutaGpu = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
$RutaIfeo = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options'
}
. $Comunes

# ---------- Estado de la PC (arriba y los interruptores) ----------
$tRefresco = {
    $d = @{}
    try {
        $proc = @(Get-CimInstance Win32_Processor)
        $d.CPU = [int]($proc | Measure-Object -Property LoadPercentage -Average).Average
        $d.CPUNAME = ([string]$proc[0].Name).Trim()
        $d.CORES = [int]($proc | Measure-Object -Property NumberOfCores -Sum).Sum
        $os = Get-CimInstance Win32_OperatingSystem
        $d.MEMLIBRE = [double]$os.FreePhysicalMemory * 1KB
        $d.MEMTOTAL = [double]$os.TotalVisibleMemorySize * 1KB
        $d.UP = ((Get-Date) - $os.LastBootUpTime).TotalSeconds
        $d.OSNAME = ([string]$os.Caption).Replace('Microsoft ', '').Trim()
    } catch {}
    try { $d.GPUNAME = ([string](@(Get-CimInstance Win32_VideoController | Where-Object { $_.Name }) | Select-Object -First 1).Name).Trim() } catch {}
    try { $c = New-Object System.IO.DriveInfo 'C'; $d.DISCO = [double]$c.AvailableFreeSpace; $d.DISCOT = [double]$c.TotalSize } catch {}
    try {
        $tz = @(Get-CimInstance -Namespace 'root/WMI' -ClassName MSAcpi_ThermalZoneTemperature -ErrorAction Stop)
        $kel = ($tz | Where-Object { $_.CurrentTemperature -gt 0 } | Measure-Object -Property CurrentTemperature -Average).Average
        if ($kel) { $d.TEMP = [int][Math]::Round($kel / 10.0 - 273.15) }
    } catch {}
    try {
        $ni = @(Get-CimInstance Win32_PerfFormattedData_Tcpip_NetworkInterface -ErrorAction Stop | Where-Object { $_.Name -notmatch 'Loopback|isatap|Teredo|Pseudo' })
        $d.NETDOWN = [double]($ni | Measure-Object -Property BytesReceivedPersec -Sum).Sum
        $d.NETUP = [double]($ni | Measure-Object -Property BytesSentPersec -Sum).Sum
    } catch {}
    try {
        $top = @(Get-Process -ErrorAction SilentlyContinue | Group-Object ProcessName | ForEach-Object {
            New-Object psobject -Property @{ N = $_.Name; Mem = [double](($_.Group | Measure-Object WorkingSet64 -Sum).Sum); Ruta = [string]($_.Group[0].Path); P = $_.Group[0] }
        } | Sort-Object { $_.Mem } -Descending | Select-Object -First 6)
        $d.TOP = @($top | ForEach-Object { $ds = ''; try { $ds = [string]$_.P.Description } catch {}; @{ N = $_.N; Mem = $_.Mem; Ruta = $_.Ruta; Desc = $ds } })
    } catch {}
    $o = Leer-Originales
    $d.CAMBIOS = @($o.Keys)
    $act = ((Correr 'powercfg.exe' '/getactivescheme') -join ' ')
    $guid = ''
    if ($act -match '([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})') { $guid = $matches[1] }
    $d.energia = ($guid -eq '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' -or $guid -eq 'e9a42b02-d5df-448d-aa00-03f14749eb61' -or ($o.ContainsKey('energia') -and $o['energia']['nuevo'] -eq $guid))
    $d.visual = ((Leer-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting') -eq 2)
    $d.transp = ((Leer-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency') -eq 0)
    $d.fondoapps = ((Leer-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled') -eq 1)
    $gm = Leer-Reg 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled'
    $d.gamemode = ($null -eq $gm -or $gm -ne 0)
    $d.dvr = ((Leer-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled') -eq 0)
    $d.mouse = ([string](Leer-Reg 'HKCU:\Control Panel\Mouse' 'MouseSpeed') -eq '0')
    $d.hags = ((Leer-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode') -eq 2)
    $d.ventana = ([string](Leer-Reg 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' 'DirectXUserGlobalSettings') -match 'SwapEffectUpgradeEnable=1')
    $d.nagle = $o.ContainsKey('nagle')
    $d.toast = ((Leer-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications' 'ToastEnabled') -eq 0)
    $d.clip = ((Leer-Reg 'HKCU:\Software\Microsoft\Clipboard' 'EnableClipboardHistory') -eq 1)
    $d.inicio = ((Leer-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled') -eq 1)
    $d.telemetria = ((Leer-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry') -eq 0)
    $d.anuncios = ((Leer-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled') -eq 0)
    $d.sugerencias = ((Leer-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SubscribedContent-338388Enabled') -eq 0 -and (Leer-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager' 'SystemPaneSuggestionsEnabled') -eq 0)
    $d.actividad = ((Leer-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'PublishUserActivities') -eq 0)
    $d.busquedaweb = ((Leer-Reg 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions') -eq 1)
    $d.doh = ([string](Leer-Reg 'HKLM:\SOFTWARE\Policies\Google\Chrome' 'DnsOverHttpsMode') -eq 'off')
    $d.autolimpieza = [bool](Get-ScheduledTask -TaskName 'OptimizadorPC-LimpiezaSemanal' -ErrorAction SilentlyContinue)
    if ($o.ContainsKey('servicios')) { $d.SERV = $o['servicios'].Count } else { $d.SERV = 0 }
    foreach ($k in 'respuesta', 'nucleos', 'throttling', 'menus', 'arranqueapps', 'cierre', 'mmcss', 'red', 'timer', 'pantallacompleta', 'vbs', 'usb', 'redahorro', 'entrega', 'edge', 'widgets', 'w_defender', 'w_ubic', 'w_finddev', 'w_tipsbloqueo', 'w_ads365', 'w_homeconfig', 'w_recall', 'w_aisvc', 'w_officecop', 'w_paintai', 'w_notepadai', 'w_edgeai', 'w_chromeai', 'w_bing', 'w_cloudsearch', 'w_storesug', 'w_webview', 'w_startrec', 'w_startphone', 'w_startuser', 'w_tbizq', 'w_taskview', 'w_endtask', 'w_lastactive', 'w_ext', 'w_ocultos', 'w_home', 'w_gallery', 'w_onedrive', 'w_preload', 'w_menuclasico', 'w_storagesense', 'w_startupdelay', 'w_lockscreen', 'w_standbynet', 'w_gamebar', 'w_updasap', 'w_noreboot', 'w_nodrivers', 'w_noautoapp', 'w_bitlocker', 'w_nosnap', 'w_nosnapassist', 'w_nosnaplayout', 'w_altab', 'w_brave') { $d[$k] = $o.ContainsKey($k) }
    $d.BLOQ = (Dominios-Bloqueados 'OptimizadorPC').Count
    $d.CONC = (Test-Path -LiteralPath ([System.IO.Path]::Combine($CarpetaDatos, 'concentracion.json')))
    try {
        $ad = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' })
        if ($ad.Count -gt 0) { $d.DNS = ((Get-DnsClientServerAddress -InterfaceIndex $ad[0].ifIndex -AddressFamily IPv4).ServerAddresses -join ',') }
    } catch {}
    $Sync.EstadoVivo = $d
}

# ---------- Prender / apagar un ajuste ----------
# $Arg = @{ K = clave; On = $true/$false }
$tToggle = {
    Log ''
    $k = $Arg.K
    if ($Arg.On) {
        if ($AjustesFinos -contains $k) {
            $marca = [System.IO.Path]::Combine($CarpetaDatos, 'ultimo_punto.txt')
            $hoy = (Get-Date).ToString('yyyy-MM-dd')
            $ultimo = ''; if (Test-Path -LiteralPath $marca) { $ultimo = ([System.IO.File]::ReadAllText($marca)).Trim() }
            if ($ultimo -ne $hoy) {
                Paso 'Creando un punto de restauración por seguridad (una sola vez por día)' -1
                try { Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue } catch {}
                try {
                    Poner-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' 'SystemRestorePointCreationFrequency' 0 'DWord'
                    Checkpoint-Computer -Description 'Optimizador de PC (antes de ajustes finos)' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
                    [System.IO.File]::WriteAllText($marca, $hoy)
                    Log '   Punto de restauración creado.'
                } catch { Log '   No se pudo crear el punto de restauración (sigo igual).' }
            }
        }
        Paso ('Activando: ' + $NombresAjustes[$k]) 40
        Activar-Ajuste $k
        Log ('   ' + $Notas[$k])
        Paso ('Listo! ' + $NombresAjustes[$k] + ': activado') 100
    } else {
        Paso ('Desactivando: ' + $NombresAjustes[$k]) 40
        Desactivar-Ajuste $k
        Paso ('Listo! ' + $NombresAjustes[$k] + ': desactivado') 100
    }
}

# ---------- Windows 11: recomendado / revertir ----------
$tWinReco = {
    Log ''
    $reco = @('w_defender', 'w_ubic', 'w_finddev', 'w_tipsbloqueo', 'w_ads365', 'w_homeconfig', 'w_recall', 'w_aisvc', 'w_officecop', 'w_paintai', 'w_notepadai', 'w_edgeai', 'w_chromeai', 'w_bing', 'w_cloudsearch', 'w_storesug', 'w_webview', 'w_startrec', 'w_startphone', 'w_startuser', 'w_tbizq', 'w_taskview', 'w_endtask', 'w_lastactive', 'w_ext', 'w_ocultos', 'w_home', 'w_gallery', 'w_onedrive', 'w_preload', 'w_menuclasico', 'w_storagesense', 'w_startupdelay', 'w_lockscreen', 'w_standbynet', 'w_gamebar', 'w_nosnap', 'w_nosnapassist', 'w_nosnaplayout', 'w_altab', 'w_brave')
    $marca = [System.IO.Path]::Combine($CarpetaDatos, 'ultimo_punto.txt')
    $hoy = (Get-Date).ToString('yyyy-MM-dd')
    $ultimo = ''; if (Test-Path -LiteralPath $marca) { $ultimo = ([System.IO.File]::ReadAllText($marca)).Trim() }
    if ($ultimo -ne $hoy) {
        Paso 'Creando un punto de restauración por seguridad' -1
        try { Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue } catch {}
        try {
            Poner-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' 'SystemRestorePointCreationFrequency' 0 'DWord'
            Checkpoint-Computer -Description 'Optimizador (antes de Windows 11 recomendado)' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
            [System.IO.File]::WriteAllText($marca, $hoy)
            Log '   Punto de restauración creado.'
        } catch { Log '   No se pudo crear el punto de restauración (sigo igual).' }
    }
    $i = 0
    foreach ($k in $reco) { $i++; Paso ('Activando: ' + $NombresAjustes[$k]) ([int](100 * $i / $reco.Count)); try { Activar-Ajuste $k; Log ('   ' + $NombresAjustes[$k]) } catch {} }
    Paso 'Listo! Quedó aplicado lo recomendado' 100
}
$tWinRevertir = {
    Log ''
    $todas = @('w_defender', 'w_ubic', 'w_finddev', 'w_tipsbloqueo', 'w_ads365', 'w_homeconfig', 'w_recall', 'w_aisvc', 'w_officecop', 'w_paintai', 'w_notepadai', 'w_edgeai', 'w_chromeai', 'w_bing', 'w_cloudsearch', 'w_storesug', 'w_webview', 'w_startrec', 'w_startphone', 'w_startuser', 'w_tbizq', 'w_taskview', 'w_endtask', 'w_lastactive', 'w_ext', 'w_ocultos', 'w_home', 'w_gallery', 'w_onedrive', 'w_preload', 'w_menuclasico', 'w_storagesense', 'w_startupdelay', 'w_lockscreen', 'w_standbynet', 'w_gamebar', 'w_updasap', 'w_noreboot', 'w_nodrivers', 'w_noautoapp', 'w_bitlocker', 'w_nosnap', 'w_nosnapassist', 'w_nosnaplayout', 'w_altab', 'w_brave')
    $o = Leer-Originales
    $hay = @($todas | Where-Object { $o.ContainsKey($_) })
    if ($hay.Count -eq 0) { Paso 'No había nada de Windows 11 aplicado' 100; return }
    $i = 0
    foreach ($k in $hay) { $i++; Paso ('Volviendo atrás: ' + $NombresAjustes[$k]) ([int](100 * $i / $hay.Count)); try { Desactivar-Ajuste $k } catch {} }
    Paso 'Listo! Todo volvió a como estaba' 100
}

# ---------- Limpieza ----------
$tEscanearLimpieza = {
    Log ''
    Paso 'Viendo cuánto se puede liberar' 1
    $res = New-Object System.Collections.ArrayList
    $i = 0
    foreach ($c in $CatsLimpieza) {
        [double]$b = -1
        if ($c.Papelera) {
            $b = 0
            foreach ($u in @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue)) { $b += Tamano-Carpeta ($u.Root + '$Recycle.Bin') }
        } elseif ($c.Dism) { $b = -1 }
        else {
            $b = 0
            $f = '*'; if ($c.Filtro) { $f = $c.Filtro }
            foreach ($d in (Resolver-Dirs $c.Dirs)) { $b += Tamano-Carpeta $d $f }
        }
        $existe = $true
        if ($c.Proc -and $b -le 0) { $existe = $false }
        if ($existe) { [void]$res.Add(@{ K = $c.K; N = $c.N; B = $b; M = $c.M }) }
        $i++
        $Sync.Progreso = 100 * $i / $CatsLimpieza.Count
    }
    $Sync.Datos = $res
    Paso 'Listo! Elegí qué limpiar' 100
}

# $Arg = lista de claves a limpiar
$tLimpiar = {
    Log ''
    $antes = Libre-C
    $i = 0
    foreach ($k in @($Arg)) {
        $c = $CatsLimpieza | Where-Object { $_.K -eq $k } | Select-Object -First 1
        if (-not $c) { continue }
        Paso ('Limpiando: ' + $c.N) ([int](100 * $i / [Math]::Max(1, @($Arg).Count)))
        if ($c.Proc -and (Get-Process -Name $c.Proc -ErrorAction SilentlyContinue)) { Log ('   Está abierto, así que se limpia solo lo que no está en uso. Cerralo para limpiar más.') }
        [double]$lib = 0
        if ($c.Papelera) {
            try { Clear-RecycleBin -Force -ErrorAction Stop } catch {}
        } elseif ($c.Dism) {
            $Sync.Progreso = -1
            $null = Correr 'dism.exe' '/Online /Cleanup-Image /StartComponentCleanup' -EnVivo
        } else {
            if ($c.K -eq 'wu') { $null = Correr 'net.exe' 'stop wuauserv /y'; $null = Correr 'net.exe' 'stop bits /y' }
            $f = '*'; if ($c.Filtro) { $f = $c.Filtro }
            foreach ($d in (Resolver-Dirs $c.Dirs)) { $lib += Vaciar-Carpeta $d $f }
            if ($c.K -eq 'wu') { $null = Correr 'net.exe' 'start wuauserv'; $null = Correr 'net.exe' 'start bits' }
            Log ('   ' + $c.N + ': ' + (Tamano $lib))
        }
        $i++
    }
    $despues = Libre-C
    $ganado = [Math]::Max(0, $despues - $antes)
    Log ('   En total se liberaron ' + (Tamano $ganado) + '. No se tocó ningún archivo tuyo.')
    $Sync.Datos = @{ Tipo = 'Limpieza'; Liberado = $ganado }
    Paso ('Listo! Se liberaron ' + (Tamano $ganado)) 100
}

# ---------- Archivos grandes y descargas viejas ----------
$tBuscarGrandes = {
    Log ''
    Paso 'Buscando archivos grandes y descargas viejas' -1
    $res = New-Object System.Collections.ArrayList
    $vistos = @{}
    $carpetas = @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('MyDocuments'), [Environment]::GetFolderPath('MyVideos'), [Environment]::GetFolderPath('MyPictures'), [Environment]::GetFolderPath('MyMusic'), [System.IO.Path]::Combine($env:USERPROFILE, 'Downloads'))
    foreach ($c in $carpetas) {
        foreach ($f in @(Get-ChildItem -LiteralPath $c -Recurse -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -ge 300MB })) {
            if (-not $vistos.ContainsKey($f.FullName)) { $vistos[$f.FullName] = 1; [void]$res.Add(@{ R = $f.FullName; B = [double]$f.Length; F = $f.LastWriteTime; G = 'grande' }) }
        }
    }
    $desc = [System.IO.Path]::Combine($env:USERPROFILE, 'Downloads')
    $limite = (Get-Date).AddDays(-90)
    foreach ($f in @(Get-ChildItem -LiteralPath $desc -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $limite -and $_.Length -ge 1MB })) {
        if (-not $vistos.ContainsKey($f.FullName)) { $vistos[$f.FullName] = 1; [void]$res.Add(@{ R = $f.FullName; B = [double]$f.Length; F = $f.LastWriteTime; G = 'vieja' }) }
    }
    $orden = @($res | Sort-Object @{ Expression = { $_.B }; Descending = $true } | Select-Object -First 300)
    $Sync.Datos = $orden
    Paso ('Listo! Se encontraron ' + $orden.Count + ' archivos') 100
}

$tPapeleraArchivos = {
    Log ''
    Paso 'Mandando los archivos a la papelera' 1
    $i = 0; [double]$tot = 0
    foreach ($a in @($Arg)) {
        try {
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($a.R, 'OnlyErrorDialogs', 'SendToRecycleBin')
            Log ('   A la papelera: ' + [System.IO.Path]::GetFileName($a.R)); $tot += $a.B
        } catch { Log ('   No se pudo: ' + [System.IO.Path]::GetFileName($a.R)) }
        $i++; $Sync.Progreso = 100 * $i / @($Arg).Count
    }
    Log '   Si te arrepentís, están en la papelera. Para liberar el espacio de verdad, vaciala (Limpieza > Papelera).'
    Paso 'Listo! Archivos en la papelera' 100
}

# ---------- Qué está abierto ----------
$tProcesos = {
    Log ''
    Paso 'Viendo qué está abierto' 20
    $cores = [Environment]::ProcessorCount
    $p1 = @{}
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) { try { $p1[$p.Id] = $p.TotalProcessorTime.TotalMilliseconds } catch {} }
    Start-Sleep -Milliseconds 1000
    $grupos = @{}
    foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
        $n = $p.ProcessName
        if (-not $grupos.ContainsKey($n)) { $grupos[$n] = @{ N = $n; Mem = 0.0; Cpu = 0.0; Desc = ''; Sis = $false; Ruta = '' } }
        $g = $grupos[$n]
        $g.Mem += [double]$p.WorkingSet64
        try { if ($p1.ContainsKey($p.Id)) { $g.Cpu += ($p.TotalProcessorTime.TotalMilliseconds - $p1[$p.Id]) / 10.0 / $cores } } catch {}
        if (-not $g.Desc) { try { $g.Desc = $p.Description } catch {} }
        if (-not $g.Ruta) { try { $g.Ruta = $p.Path } catch {} }
    }
    $res = New-Object System.Collections.ArrayList
    foreach ($g in $grupos.Values) {
        $g.Sis = ($g.N -match ('^(' + $SistemaProc + ')$')) -or (-not $g.Ruta) -or ($g.Ruta -like ($env:windir + '\*'))
        [void]$res.Add($g)
    }
    $Sync.Datos = @($res | Sort-Object @{ Expression = { $_.Mem }; Descending = $true })
    Paso 'Listo! Mirá la lista' 100
}
$tCerrarProcesos = {
    Log ''
    $antes = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory
    Paso 'Cerrando lo marcado' 10
    $mal = 0
    foreach ($a in @($Arg)) {
        if (-not @(Get-Process -Name $a.N -ErrorAction SilentlyContinue).Count) { Log ('   Ya estaba cerrado: ' + $a.T); continue }
        try { Stop-Process -Name $a.N -Force -ErrorAction Stop; Log ('   Cerrado: ' + $a.T) } catch { $mal++; Log ('   No se pudo cerrar: ' + $a.T) }
    }
    Start-Sleep -Seconds 1
    $despues = (Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory
    $g = ([double]$despues - [double]$antes) * 1KB
    if ($g -gt 0) { Log ('   Se liberaron ' + (Tamano $g) + ' de memoria.') }
    if ($mal) { Paso 'Terminado, pero algo no se pudo cerrar' 100 } else { Paso 'Listo! Cerrado' 100 }
}

# ---------- Programas que arrancan con Windows ----------
$tArranque = {
    Log ''
    Paso 'Viendo qué arranca con Windows' 30
    $ap = 'Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
    $fuentes = @(
        @{ Tipo = 'reg'; Ruta = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; Apr = "HKCU:\$ap\Run" }
        @{ Tipo = 'reg'; Ruta = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run'; Apr = "HKLM:\$ap\Run" }
        @{ Tipo = 'reg'; Ruta = 'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; Apr = "HKLM:\$ap\Run32" }
        @{ Tipo = 'dir'; Ruta = [Environment]::GetFolderPath('Startup'); Apr = "HKCU:\$ap\StartupFolder" }
        @{ Tipo = 'dir'; Ruta = [Environment]::GetFolderPath('CommonStartup'); Apr = "HKLM:\$ap\StartupFolder" }
    )
    $res = New-Object System.Collections.ArrayList
    foreach ($f in $fuentes) {
        $items = @()
        if ($f.Tipo -eq 'reg') {
            try {
                $k = Get-Item -LiteralPath $f.Ruta -ErrorAction Stop
                foreach ($n in $k.GetValueNames()) { if ($n) { $items += , @($n, [string]$k.GetValue($n, $null, 'DoNotExpandEnvironmentNames'), [string]$k.GetValueKind($n)) } }
            } catch {}
        } else {
            foreach ($x in @(Get-ChildItem -LiteralPath $f.Ruta -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' })) { $items += , @($x.Name, $x.FullName, '') }
        }
        foreach ($it in $items) {
            $v = Leer-Reg $f.Apr $it[0]
            $on = $true
            if ($v -is [byte[]] -and $v.Length -gt 0 -and ($v[0] -band 1) -eq 1) { $on = $false }
            [void]$res.Add(@{ N = $it[0]; Cmd = $it[1]; Kind = $it[2]; Apr = $f.Apr; Fuente = $f.Ruta; Tipo = $f.Tipo; On = $on; Sacado = $false })
        }
    }
    # Los que sacó el Optimizador (guardados aparte para poder devolverlos)
    $rj = [System.IO.Path]::Combine($CarpetaDatos, 'arranque_sacado.json')
    if (Test-Path -LiteralPath $rj) {
        try {
            foreach ($x in @([System.IO.File]::ReadAllText($rj) | ConvertFrom-Json)) {
                if ($x) { [void]$res.Add(@{ N = [string]$x.N; Cmd = [string]$x.Cmd; Kind = [string]$x.Kind; Apr = [string]$x.Apr; Fuente = [string]$x.Fuente; Tipo = [string]$x.Tipo; Copia = [string]$x.Copia; On = $false; Sacado = $true }) }
            }
        } catch {}
    }
    $Sync.Datos = @($res | Sort-Object { $_.N })
    Paso ('Listo! ' + $res.Count + ' programas en la lista') 100
}
# $Arg = @{ Items; On }
$tArranqueCambiar = {
    Log ''
    $rj = [System.IO.Path]::Combine($CarpetaDatos, 'arranque_sacado.json')
    $guardados = New-Object System.Collections.ArrayList
    if (Test-Path -LiteralPath $rj) { try { foreach ($x in @([System.IO.File]::ReadAllText($rj) | ConvertFrom-Json)) { if ($x) { [void]$guardados.Add(@{ N = [string]$x.N; Cmd = [string]$x.Cmd; Kind = [string]$x.Kind; Apr = [string]$x.Apr; Fuente = [string]$x.Fuente; Tipo = [string]$x.Tipo; Copia = [string]$x.Copia }) } } } catch { Log 'Ojo: no se pudo leer la lista de guardados.'; Paso 'No se cambió nada' 100; return } }
    function Guardar-Lista {
        $tmp = $rj + '.tmp'
        [System.IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject @($guardados) -Depth 3), (New-Object System.Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $rj) { Copy-Item -LiteralPath $rj -Destination ($rj + '.bak') -Force }
        Move-Item -LiteralPath $tmp -Destination $rj -Force
    }
    $carpCopias = [System.IO.Path]::Combine($CarpetaDatos, 'ArranqueSacado')
    if ($Arg.On) { Paso 'Volviendo a activar al arranque' 30 } else { Paso 'Sacando del arranque' 30 }
    foreach ($a in @($Arg.Items)) {
        try {
            if (-not $Arg.On) {
                if ($a.Sacado) { continue }
                # 1) Se guarda una copia, 2) se saca, 3) se revisa que haya salido
                $copia = ''
                if ($a.Tipo -eq 'dir') {
                    $null = New-Item -ItemType Directory -Path $carpCopias -Force
                    $copia = [System.IO.Path]::Combine($carpCopias, ([guid]::NewGuid().ToString('N').Substring(0, 8) + '_' + $a.N))
                    Copy-Item -LiteralPath $a.Cmd -Destination $copia -Force -ErrorAction Stop
                }
                $nueva = @{ N = $a.N; Cmd = $a.Cmd; Kind = $a.Kind; Apr = $a.Apr; Fuente = $a.Fuente; Tipo = $a.Tipo; Copia = $copia }
                [void]$guardados.Add($nueva)
                Guardar-Lista
                try {
                    if ($a.Tipo -eq 'dir') { Remove-Item -LiteralPath $a.Cmd -Force -ErrorAction Stop }
                    else { Remove-ItemProperty -LiteralPath $a.Fuente -Name $a.N -ErrorAction Stop }
                } catch {}
                $sigue = $false
                if ($a.Tipo -eq 'dir') { $sigue = Test-Path -LiteralPath $a.Cmd } else { $sigue = ($null -ne (Leer-Reg $a.Fuente $a.N)) }
                if ($sigue) {
                    # No se pudo sacar: se borra la copia de la lista para que no quede repetido
                    $guardados.Remove($nueva); Guardar-Lista
                    if ($copia) { Remove-Item -LiteralPath $copia -Force -ErrorAction SilentlyContinue }
                    Log ('   No se pudo sacar: ' + $a.N)
                } else { Log ('   Ya no arranca solo: ' + $a.N) }
            } else {
                if ($a.Sacado) {
                    if ($a.Tipo -eq 'dir') {
                        if ($a.Copia -and (Test-Path -LiteralPath $a.Copia)) { Copy-Item -LiteralPath $a.Copia -Destination $a.Cmd -Force -ErrorAction Stop }
                    } else {
                        $kind = 'String'; if ($a.Kind -eq 'ExpandString') { $kind = 'ExpandString' }
                        Poner-Reg $a.Fuente $a.N $a.Cmd $kind
                    }
                    $quitar = @($guardados | Where-Object { $_.N -eq $a.N -and $_.Fuente -eq $a.Fuente })
                    foreach ($q in $quitar) { $guardados.Remove($q) }
                    Guardar-Lista
                    if ($a.Tipo -eq 'dir' -and $a.Copia) { Remove-Item -LiteralPath $a.Copia -Force -ErrorAction SilentlyContinue }
                }
                # También se saca la marca de "desactivado" de Windows, por si estaba
                if ($null -ne (Leer-Reg $a.Apr $a.N)) { Poner-Reg $a.Apr $a.N ([byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) 'Binary' }
                Log ('   Arranca otra vez: ' + $a.N)
            }
        } catch { Log ('   No se pudo cambiar ' + $a.N + ': ' + $_.Exception.Message) }
    }
    Log '   No se desinstaló nada: los programas siguen en la PC, solo no se abren solos al prenderla.'
    Paso 'Listo! Se nota la próxima vez que prendas la PC' 100
}

# ---------- Gaming ----------
$tModoGaming = {
    Log ''
    if ($Arg -eq 'on') {
        Paso 'Activando el modo gaming' 10
        foreach ($k in 'energia', 'gamemode', 'dvr', 'toast') { Activar-Ajuste $k; Log ('   ' + $NombresAjustes[$k] + ': activado') }
        $null = Correr 'ipconfig.exe' '/flushdns'
        Log '   Listo para jugar: máxima potencia, sin grabación de fondo y sin avisos de Windows.'
        Paso 'Listo! Modo gaming activado' 100
    } else {
        Paso 'Desactivando el modo gaming' 10
        foreach ($k in 'energia', 'dvr', 'toast') { Desactivar-Ajuste $k; Log ('   ' + $NombresAjustes[$k] + ': como antes') }
        Paso 'Listo! Modo gaming desactivado' 100
    }
}

$tJuegos = {
    Paso 'Revisando tus juegos' 50
    $res = New-Object System.Collections.ArrayList
    $vistos = @{}
    foreach ($ruta in @($Arg)) {
        if (-not $ruta -or $vistos.ContainsKey($ruta)) { continue }
        $vistos[$ruta] = 1
        $exe = [System.IO.Path]::GetFileName($ruta)
        $gpu = ([string](Leer-Reg $RutaGpu $ruta) -match 'GpuPreference=2')
        $pri = ((Leer-Reg ($RutaIfeo + '\' + $exe + '\PerfOptions') 'CpuPriorityClass') -eq 3)
        [void]$res.Add(@{ R = $ruta; Gpu = $gpu; Pri = $pri; Existe = (Test-Path -LiteralPath $ruta) })
    }
    $Sync.Datos = $res
    Paso 'Listo!' 100
}
# $Arg = @{ Rutas; On }
$tJuegoCambiar = {
    Log ''
    foreach ($ruta in @($Arg.Rutas)) {
        $exe = [System.IO.Path]::GetFileName($ruta)
        $po = $RutaIfeo + '\' + $exe + '\PerfOptions'
        if ($Arg.On) {
            Poner-Reg $RutaGpu $ruta 'GpuPreference=2;' 'String'
            Poner-Reg $po 'CpuPriorityClass' 3 'DWord'
            Log ('   ' + $exe + ': placa de video potente y prioridad alta')
        } else {
            Remove-ItemProperty -LiteralPath $RutaGpu -Name $ruta -ErrorAction SilentlyContinue
            Remove-ItemProperty -LiteralPath $po -Name 'CpuPriorityClass' -ErrorAction SilentlyContinue
            try { if (@((Get-Item -LiteralPath $po -ErrorAction Stop).GetValueNames()).Count -eq 0) { Remove-Item -LiteralPath $po -Force -ErrorAction SilentlyContinue } } catch {}
            Log ('   ' + $exe + ': como antes')
        }
    }
    Paso 'Listo! Se aplica la próxima vez que abras el juego' 100
}


# ---------- Internet ----------
# $Arg = @{ N = nombre; S = servidores (vacío = automático) }
$tDns = {
    Log ''
    Paso ('Cambiando el DNS: ' + $Arg.N) 30
    $o = Leer-Originales
    $ads = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })
    if ($ads.Count -eq 0) { Log '   No hay ninguna conexión activa.'; Paso 'No se cambió nada' 100; return }
    if (@($Arg.S).Count -gt 0) {
        if (-not $o.ContainsKey('dns')) { $o['dns'] = @{} }
        foreach ($a in $ads) {
            $clave = [string]$a.ifIndex
            if (-not $o['dns'].ContainsKey($clave)) {
                $ns = [string](Leer-Reg ('HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\' + $a.InterfaceGuid) 'NameServer')
                if ($ns) { $o['dns'][$clave] = $ns } else { $o['dns'][$clave] = '__dhcp__' }
            }
            try { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses @($Arg.S) -ErrorAction Stop; Log ('   ' + $a.Name + ': ' + (@($Arg.S) -join ', ')) } catch { Log ('   No se pudo en ' + $a.Name) }
        }
        Guardar-Originales $o
        # Si es el DNS Familiar (filtra adultos), hay que apagar el DNS seguro del navegador para que no lo saltee
        if ((@($Arg.S) -join ',') -like '208.67.222.123*') {
            Activar-Ajuste 'doh'
            Log '   Se apagó el DNS seguro de los navegadores para que no puedan saltear el filtro.'
            Log '   Cerrá el navegador por completo (incluido el icono al lado del reloj) y volvé a abrirlo.'
        }
        $null = Correr 'ipconfig.exe' '/flushdns'
    } else {
        foreach ($a in $ads) {
            $clave = [string]$a.ifIndex
            $orig = '__dhcp__'
            if ($o.ContainsKey('dns') -and $o['dns'].ContainsKey($clave)) { $orig = $o['dns'][$clave] }
            try {
                if ($orig -eq '__dhcp__') { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses -ErrorAction Stop }
                else { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses @($orig -split '[, ]+' | Where-Object { $_ }) -ErrorAction Stop }
                Log ('   ' + $a.Name + ': automático')
            } catch {}
        }
        if ($o.ContainsKey('dns')) { $o.Remove('dns'); Guardar-Originales $o }
    }
    try { Clear-DnsClientCache } catch {}
    Paso ('Listo! DNS: ' + $Arg.N) 100
}

$tBloquear = {
    Log ''
    try { $Sync.BloqueoFaltan = 0 } catch {}
    Paso 'Bloqueando páginas' 40
    $antes = Dominios-Bloqueados 'OptimizadorPC'
    Bloquear-Dominios @($Arg) 'OptimizadorPC'
    $despues = Dominios-Bloqueados 'OptimizadorPC'
    $nuevas = @($despues | Where-Object { $antes -notcontains $_ })
    foreach ($d in $nuevas) { Log ('   Bloqueada: ' + $d) }
    $pedidas = @(@($Arg) | ForEach-Object { ([string]$_).Trim().ToLower() -replace '^https?://', '' -replace '/.*$', '' -replace '^www\.', '' } | Where-Object { $_ -match '^[a-z0-9][a-z0-9\.\-]*\.[a-z]{2,}$' })
    $faltan = @($pedidas | Where-Object { $despues -notcontains $_ -and $antes -notcontains $_ })
    try { $Sync.BloqueoFaltan = $faltan.Count } catch {}
    if ($faltan.Count -gt 0) { Log ('   OJO: no se pudieron escribir ' + $faltan.Count + ' bloqueos. El archivo de bloqueos puede estar protegido (antivirus o permisos de Windows). Avisame y lo reviso.') }
    $ya = @($pedidas | Where-Object { $antes -contains $_ }).Count
    if ($ya -gt 0) { Log ('   ' + $ya + ' ya estaban bloqueadas.') }
    # Apagar el "DNS seguro" de los navegadores para que no puedan saltear el bloqueo
    Activar-Ajuste 'doh'
    Log '   Se apagó el DNS seguro de los navegadores para que no puedan saltear el bloqueo.'
    Log '   IMPORTANTE: cerrá el navegador POR COMPLETO (incluido el icono al lado del reloj) y volvé a abrirlo para que el bloqueo tenga efecto.'
    Paso ('Listo! Se bloquearon ' + $nuevas.Count + ' páginas nuevas') 100
}
$tDesbloquear = {
    Log ''
    Paso 'Desbloqueando páginas' 40
    Desbloquear-Dominios @($Arg) 'OptimizadorPC'
    Paso 'Listo! Páginas desbloqueadas' 100
}
# Rangos de servidores de Telegram (se cortan con el firewall; no se saltea con DNS seguro)
$IpsTelegram = @('91.108.4.0/22', '91.108.8.0/22', '91.108.12.0/22', '91.108.16.0/22', '91.108.20.0/22', '91.108.56.0/22', '95.161.64.0/20', '149.154.160.0/20', '185.76.151.0/24', '2001:67c:4e8::/48', '2001:b28:f23d::/48', '2001:b28:f23f::/48', '2a0a:f280::/32')
$tTelegramOn = {
    Log ''
    Paso 'Bloqueando Telegram (app y web)' 40
    $ips = @('91.108.4.0/22', '91.108.8.0/22', '91.108.12.0/22', '91.108.16.0/22', '91.108.20.0/22', '91.108.56.0/22', '95.161.64.0/20', '149.154.160.0/20', '185.76.151.0/24', '2001:67c:4e8::/48', '2001:b28:f23d::/48', '2001:b28:f23f::/48', '2a0a:f280::/32')
    try { Get-NetFirewallRule -DisplayName 'Optimizador bloqueo: Telegram' -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue } catch {}
    try {
        $null = New-NetFirewallRule -DisplayName 'Optimizador bloqueo: Telegram' -Direction Outbound -Action Block -RemoteAddress $ips -Profile Any -ErrorAction Stop
        $null = New-NetFirewallRule -DisplayName 'Optimizador bloqueo: Telegram' -Direction Inbound -Action Block -RemoteAddress $ips -Profile Any -ErrorAction Stop
        Log '   Se cortó la conexión a los servidores de Telegram (app y web).'
    } catch { Log ('   No se pudo crear la regla del firewall: ' + $_.Exception.Message) }
    $null = Bloquear-Dominios @('telegram.org', 't.me', 'telegram.me', 'telegram.dog', 'tx.me', 'desktop.telegram.org') 'OptimizadorPC'
    Paso 'Listo! Telegram bloqueado' 100
}
$tTelegramOff = {
    Log ''
    Paso 'Desbloqueando Telegram' 40
    try { Get-NetFirewallRule -DisplayName 'Optimizador bloqueo: Telegram' -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue } catch {}
    $null = Desbloquear-Dominios @('telegram.org', 't.me', 'telegram.me', 'telegram.dog', 'tx.me', 'desktop.telegram.org') 'OptimizadorPC'
    Paso 'Listo! Telegram desbloqueado' 100
}
$tTelegramEstado = {
    $r = @(Get-NetFirewallRule -DisplayName 'Optimizador bloqueo: Telegram' -ErrorAction SilentlyContinue)
    $Sync.Datos = @{ On = ($r.Count -gt 0) }
}
$tListaBloqueo = {
    # Listas completas: si están bloqueadas, se actualizan solas una vez por semana
    $grandes = @{}
    foreach ($cat in @($UrlListas.Keys)) {
        $on = (Contar-Lista ('OptimizadorPC-' + $cat)) -gt 0
        if ($on) { if (Bajar-ListaGrande $cat) { $null = Bloquear-Lista (Leer-ListaGrande $cat) ('OptimizadorPC-' + $cat) } }
        $grandes[$cat] = @{ On = $on; N = @(Leer-ListaGrande $cat).Count }
    }
    $Sync.Grandes = $grandes
    # Si hay candados y alguien borró la tarea que los cuida, se vuelve a crear
    $cands = @(Leer-Candados)
    if ($cands.Count -gt 0) {
        Instalar-Guardian
        # Si una categoría con candado tiene páginas nuevas, se bloquean y entran al mismo candado
        $porCat = @{}
        foreach ($c in $cands) {
            $cat = [string]$c.Categoria; if (-not $cat) { $cat = ([string]$c.Nombre).ToLower() }
            if (-not ($Arg -and $Arg.Listas -and $Arg.Listas.ContainsKey($cat))) { continue }
            if (-not $porCat.ContainsKey($cat)) { $porCat[$cat] = New-Object System.Collections.ArrayList }
            [void]$porCat[$cat].Add($c)
        }
        foreach ($cat in @($porCat.Keys)) {
            $tiene = @{}
            foreach ($c in $porCat[$cat]) { foreach ($d in @($c.Dominios)) { $tiene[([string]$d).ToLower()] = 1 } }
            # La lista completa entra al candado (o se actualiza) si está bloqueada
            if ($grandes.ContainsKey($cat) -and $grandes[$cat].On -and (-not [string]$porCat[$cat][0].Lista -or (Lista-SinSincronizar $cat))) {
                $rl = Enviar-Pedido @{ Tipo = 'lista'; Id = [string]$porCat[$cat][0].Id; Lista = $cat }
                if ($rl -and $rl.Ok) { $null = Marcar-ListaSincronizada $cat }
            }
            $faltan = @(@($Arg.Listas[$cat]) | Where-Object { -not $tiene.ContainsKey($_) })
            if ($faltan.Count -eq 0) { continue }
            $null = Bloquear-Lista $faltan 'OptimizadorPC'
            $c = $porCat[$cat][0]
            $r = Enviar-Pedido @{ Tipo = 'sumar'; Id = [string]$c.Id; Dominios = $faltan }
            if (-not ($r -and $r.Ok)) {
                # Guardián de una versión anterior: se pone otro candado hasta la misma fecha
                $v = $null; try { $v = [DateTime]::Parse([string]$c.Hasta, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) } catch {}
                if ($v -and $v -gt [DateTime]::Now) {
                    $dias = [int][Math]::Ceiling(($v - [DateTime]::Now).TotalDays)
                    $null = Enviar-Pedido @{ Tipo = 'crear'; Nombre = [string]$c.Nombre; Categoria = $cat; Dominios = $faltan; Dias = $dias; Clave = '' }
                }
            }
        }
    }
    # Las de las listas completas no se muestran una por una (son miles)
    $deListas = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($cat in @($UrlListas.Keys)) { foreach ($d in (Leer-ListaGrande $cat)) { [void]$deListas.Add($d) } }
    $Sync.Datos = @(Dominios-Bloqueados 'OptimizadorPC' | Where-Object { -not $deListas.Contains([string]$_) })
    try { $Sync.TgOn = (@(Get-NetFirewallRule -DisplayName 'Optimizador bloqueo: Telegram' -ErrorAction SilentlyContinue).Count -gt 0) } catch { $Sync.TgOn = $false }
}
$tListaGrande = {
    Log ''
    $cat = [string]$Arg.Cat
    if ($Arg.On) {
        Paso ('Bajando la lista completa de ' + $Arg.Nombre) -1
        if (-not (Bajar-ListaGrande $cat)) { Log '   Los sitios principales quedaron bloqueados igual.'; Log '   Solo falló la lista extra (los miles de sitios adicionales), porque la red no la dejó bajar. Probá de nuevo más tarde.'; Paso 'Sitios principales bloqueados (faltó la lista extra)' 100; return }
        $doms = Leer-ListaGrande $cat
        Paso ('Bloqueando ' + $doms.Count + ' páginas') 60
        $n = Bloquear-Lista $doms ('OptimizadorPC-' + $cat)
        Activar-Ajuste 'doh'
        Log ('   Se bloquearon ' + $n + ' páginas de ' + $Arg.Nombre + '.')
        Log '   La lista se actualiza sola una vez por semana.'
        Paso ('Listo! Lista completa de ' + $Arg.Nombre + ' bloqueada') 100
    } else {
        Paso ('Desbloqueando la lista completa de ' + $Arg.Nombre) 50
        Desbloquear-Lista ('OptimizadorPC-' + $cat)
        Paso 'Listo! Lista completa desbloqueada' 100
    }
}
$tCandadoCrear = {
    Log ''
    Paso 'Preparando el candado' 15
    Instalar-Guardian
    Paso 'Bloqueando las páginas' 40
    Bloquear-Dominios @($Arg.Dominios) 'OptimizadorPC'
    Activar-Ajuste 'doh'
    Paso 'Guardando el candado (puede tardar hasta un minuto)' 65
    $doms = @($Arg.Dominios)
    $lista = ''
    if ($Arg.Categoria -and $UrlListas.ContainsKey([string]$Arg.Categoria) -and (Contar-Lista ('OptimizadorPC-' + $Arg.Categoria)) -gt 0) { $lista = [string]$Arg.Categoria }
    # Si ahora está puesto el DNS Familiar, el candado también lo traba (el guardián lo repone solo)
    $dns = ''
    if (([string]$Sync.EstadoVivo.DNS) -like '208.67.222.123*') { $dns = '208.67.222.123,208.67.220.123' }
    # Si Telegram está bloqueado por firewall, el candado también lo traba
    $tg = ''
    try { if (@(Get-NetFirewallRule -DisplayName 'Optimizador bloqueo: Telegram' -ErrorAction SilentlyContinue).Count -gt 0) { $tg = '1' } } catch {}
    $r = Enviar-Pedido @{ Tipo = 'crear'; Nombre = $Arg.Nombre; Categoria = $Arg.Categoria; Dominios = $doms; Dias = $Arg.Dias; Clave = $Arg.Clave; Lista = $lista; Dns = $dns; Tg = $tg }
    if ($lista) { $null = Marcar-ListaSincronizada $lista }
    $Sync.Datos = $r
    if ($r -and $r.Ok) {
        Log ('   Candado puesto: ' + $Arg.Nombre + ' (' + $doms.Count + ' páginas' + $(if ($lista) { ' + la lista completa' } else { '' }) + $(if ($dns) { ' + el DNS familiar' } else { '' }) + ').')
        Log '   Si alguien las desbloquea a mano, se vuelven a bloquear solas en menos de un minuto, aunque el programa esté cerrado.'
        Paso 'Listo! Candado puesto' 100
    } else {
        Log '   Las páginas quedaron bloqueadas, pero el candado no se pudo guardar. Probá de nuevo en un minuto.'
        Paso 'No se pudo poner el candado' 100
    }
}
$tCandadoQuitar = {
    Log ''
    Paso 'Quitando el candado (puede tardar hasta un minuto)' 50
    $r = Enviar-Pedido @{ Tipo = 'quitar'; Id = $Arg.Id; Clave = $Arg.Clave }
    $Sync.Datos = $r
    if ($r -and $r.Ok) { Log '   Las páginas siguen bloqueadas: ahora las podés desbloquear como siempre.'; Paso 'Listo! Candado quitado' 100 }
    elseif ($r -and $r.Msg -eq 'clave') { Paso 'Contraseña incorrecta: el candado sigue puesto' 100 }
    elseif ($r -and $r.Msg -eq 'tiempo') { Paso 'Todavía no se cumplió el tiempo del candado' 100 }
    else { Paso 'Windows no respondió: probá de nuevo en un minuto' 100 }
}

$tPrueba = {
    Log ''
    $res = @{}
    $dest = @(
        @('Google', '8.8.8.8'), @('Cloudflare', '1.1.1.1'),
        @('Servidores de juegos en Brasil', 'dynamodb.sa-east-1.amazonaws.com'),
        @('Servidores de juegos en EE.UU.', 'dynamodb.us-east-1.amazonaws.com')
    )
    $i = 0
    $pings = @()
    foreach ($d in $dest) {
        Paso ('Midiendo la demora con ' + $d[0]) (5 + 10 * $i)
        try {
            $r = @(Test-Connection -ComputerName $d[1] -Count 4 -ErrorAction Stop)
            $ms = [int]($r | Measure-Object -Property ResponseTime -Average).Average
            $perd = 4 - $r.Count
            $txt = '   ' + $d[0] + ': ' + $ms + ' ms'
            if ($perd -gt 0) { $txt += '  (se perdieron ' + $perd + ' de 4)' }
            Log $txt
            $pings += $ms
        } catch { Log ('   ' + $d[0] + ': no responde') }
        $i++
    }
    Paso 'Midiendo la velocidad de descarga (unos segundos)' 50
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $wc = New-Object System.Net.WebClient
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $bytes = $wc.DownloadData('https://speed.cloudflare.com/__down?bytes=25000000')
        $sw.Stop()
        $mbps = [Math]::Round(($bytes.Length * 8) / $sw.Elapsed.TotalSeconds / 1e6, 1)
        $res.Mbps = $mbps
        Log ('   Velocidad de descarga: ' + $mbps + ' Mbps')
    } catch { Log '   No se pudo medir la velocidad de descarga.' }
    if ($pings.Count -gt 0) { $res.Ping = [int]($pings | Measure-Object -Minimum).Minimum }
    if ($res.Ping) {
        if ($res.Ping -le 40) { Log '   Demora excelente para jugar online.' } elseif ($res.Ping -le 90) { Log '   Demora buena para jugar.' } else { Log '   Demora alta: probá con cable en vez de WiFi.' }
    }
    $Sync.Datos = $res
    Paso 'Listo! Prueba terminada' 100
}

$tRedFlush = { Log ''; Paso 'Limpiando la memoria de direcciones (DNS)' 50; $null = Correr 'ipconfig.exe' '/flushdns'; Paso 'Listo! DNS limpio' 100 }
$tRedRenovar = { Log ''; Paso 'Pidiendo una dirección nueva al router (se corta unos segundos)' -1; $null = Correr 'ipconfig.exe' '/release'; $null = Correr 'ipconfig.exe' '/renew'; Paso 'Listo! Conexión renovada' 100 }
$tRedReset = {
    Log ''
    Paso 'Reiniciando la configuración de red de Windows' -1
    $null = Correr 'netsh.exe' 'winsock reset' -EnVivo
    $null = Correr 'netsh.exe' 'int ip reset' -EnVivo
    $null = Correr 'ipconfig.exe' '/flushdns'
    Log '   Reiniciá la PC para terminar. Si tenías un DNS elegido, revisalo después.'
    Paso 'Listo! Reiniciá la PC para terminar' 100
}

# ---------- Concentración ----------
# $Arg = @{ Sitios; Minutos (0 = sin fin); CerrarJuegos }
$tConcentrar = {
    Log ''
    Paso 'Empezando la concentración' 10
    $ruta = [System.IO.Path]::Combine($CarpetaDatos, 'concentracion.json')
    $o = Leer-Originales
    $toastNuestro = -not $o.ContainsKey('toast')
    Bloquear-Dominios @($Arg.Sitios) 'OptimizadorPC-Concentracion'
    Log ('   Páginas bloqueadas: ' + @($Arg.Sitios).Count)
    if ($toastNuestro) { Activar-Ajuste 'toast' }
    Log '   Avisos de Windows apagados.'
    if ($Arg.CerrarJuegos) {
        foreach ($n in 'steam', 'steamwebhelper', 'epicgameslauncher', 'discord', 'battle.net', 'riotclientservices', 'eadesktop', 'origin', 'upc', 'ubisoftconnect') {
            $p = Get-Process -Name $n -ErrorAction SilentlyContinue
            if ($p) { try { $p | Stop-Process -Force; Log ('   Cerrado: ' + $n) } catch {} }
        }
    }
    $fin = $null
    if ([int]$Arg.Minutos -gt 0) { $fin = (Get-Date).AddMinutes([int]$Arg.Minutos) }
    $info = @{ Fin = $(if ($fin) { $fin.ToString('o') } else { '' }); Toast = $toastNuestro }
    [System.IO.File]::WriteAllText($ruta, (ConvertTo-Json $info), (New-Object System.Text.UTF8Encoding($false)))
    if ($fin) {
        # Por si cerrás el programa: Windows la termina solo a la hora elegida
        $script = [System.IO.Path]::Combine($CarpetaDatos, 'fin_concentracion.ps1')
        $contenido = @'
$h = Join-Path $env:windir 'System32\drivers\etc\hosts'
$c = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'OptimizadorPC\concentracion.json'
try { $l = [IO.File]::ReadAllLines($h) | Where-Object { $_ -notmatch '#\s*OptimizadorPC-Concentracion\s*$' }; [IO.File]::WriteAllLines($h, [string[]]$l, (New-Object Text.ASCIIEncoding)); ipconfig /flushdns | Out-Null } catch {}
try { $j = Get-Content -Raw $c | ConvertFrom-Json; if ($j.Toast) { Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications' ToastEnabled 1; Set-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings' NOC_GLOBAL_SETTING_TOASTS_ENABLED 1 } } catch {}
Remove-Item $c -Force -ErrorAction SilentlyContinue
Unregister-ScheduledTask -TaskName 'OptimizadorPC-FinConcentracion' -Confirm:$false -ErrorAction SilentlyContinue
'@
        [System.IO.File]::WriteAllText($script, $contenido, (New-Object System.Text.UTF8Encoding($true)))
        try {
            $acc = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $script + '"')
            $trg = New-ScheduledTaskTrigger -Once -At $fin
            $pri = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
            $null = Register-ScheduledTask -TaskName 'OptimizadorPC-FinConcentracion' -Action $acc -Trigger $trg -Principal $pri -Force
        } catch { Log '   Ojo: dejá el programa abierto para que termine sola.' }
        Log ('   Termina sola a las ' + $fin.ToString('HH:mm') + ', aunque cierres el programa.')
    } else { Log '   Dura hasta que toques "Terminar ahora".' }
    Log '   Si tenés el navegador abierto, cerralo y abrilo para que se note el bloqueo.'
    $Sync.Conc = @{ Ok = $true; Fin = $fin }
    Paso 'Listo! Concentración activada' 100
}
$tTerminarConc = {
    Log ''
    Paso 'Terminando la concentración' 30
    $ruta = [System.IO.Path]::Combine($CarpetaDatos, 'concentracion.json')
    $toast = $false
    try { $toast = [bool](([System.IO.File]::ReadAllText($ruta) | ConvertFrom-Json).Toast) } catch {}
    Desbloquear-Dominios $null 'OptimizadorPC-Concentracion'
    if ($toast) { Desactivar-Ajuste 'toast' }
    Remove-Item -LiteralPath $ruta -Force -ErrorAction SilentlyContinue
    try { Unregister-ScheduledTask -TaskName 'OptimizadorPC-FinConcentracion' -Confirm:$false -ErrorAction SilentlyContinue } catch {}
    Log '   Las páginas y los avisos volvieron a la normalidad.'
    Paso 'Listo! Terminó la concentración' 100
}

# ---------- Ordenar el escritorio ----------
$tOrdenar = {
    Log ''
    Paso 'Ordenando el escritorio' 20
    $esc = [Environment]::GetFolderPath('Desktop')
    $dest = [System.IO.Path]::Combine($esc, 'Escritorio ordenado')
    $tipos = [ordered]@{
        'Imágenes' = 'jpg|jpeg|png|gif|bmp|webp|heic|svg|ico|tif|tiff'
        'Videos' = 'mp4|mkv|avi|mov|wmv|webm|flv|m4v'
        'Música' = 'mp3|wav|flac|m4a|ogg|aac|wma'
        'Documentos' = 'pdf|doc|docx|txt|xls|xlsx|ppt|pptx|odt|ods|csv|rtf|md'
        'Comprimidos' = 'zip|rar|7z|tar|gz'
        'Instaladores' = 'exe|msi|apk'
    }
    $movidos = New-Object System.Collections.ArrayList
    foreach ($f in @(Get-ChildItem -LiteralPath $esc -File -Force -ErrorAction SilentlyContinue)) {
        if ($f.Extension -match '^\.(lnk|url|ini)$' -or $f.Attributes -band [IO.FileAttributes]::Hidden) { continue }
        $ext = $f.Extension.TrimStart('.').ToLower()
        $carpeta = 'Otros'
        foreach ($t in $tipos.Keys) { if ($ext -match ('^(' + $tipos[$t] + ')$')) { $carpeta = $t; break } }
        $d = [System.IO.Path]::Combine($dest, $carpeta)
        $null = New-Item -ItemType Directory -Path $d -Force
        $nuevo = [System.IO.Path]::Combine($d, $f.Name)
        $k = 2
        while (Test-Path -LiteralPath $nuevo) { $nuevo = [System.IO.Path]::Combine($d, ($f.BaseName + ' (' + $k + ')' + $f.Extension)); $k++ }
        try { Move-Item -LiteralPath $f.FullName -Destination $nuevo -ErrorAction Stop; [void]$movidos.Add(@{ De = $f.FullName; A = $nuevo }) } catch {}
    }
    if ($movidos.Count -gt 0) {
        [System.IO.File]::WriteAllText([System.IO.Path]::Combine($CarpetaDatos, 'ultimo_orden.json'), (ConvertTo-Json -InputObject @($movidos) -Depth 3), (New-Object System.Text.UTF8Encoding($false)))
    }
    Log ('   Se ordenaron ' + $movidos.Count + ' archivos en la carpeta "Escritorio ordenado".')
    Log '   Los accesos directos quedaron donde estaban. Si no te gusta, tocá "Deshacer el último orden".'
    Paso ('Listo! ' + $movidos.Count + ' archivos ordenados') 100
}
$tDeshacerOrden = {
    Log ''
    Paso 'Devolviendo los archivos al escritorio' 30
    $r = [System.IO.Path]::Combine($CarpetaDatos, 'ultimo_orden.json')
    if (-not (Test-Path -LiteralPath $r)) { Paso 'No hay ningún orden para deshacer' 100; return }
    $n = 0
    foreach ($m in @([System.IO.File]::ReadAllText($r) | ConvertFrom-Json)) {
        if ((Test-Path -LiteralPath $m.A) -and -not (Test-Path -LiteralPath $m.De)) { try { Move-Item -LiteralPath $m.A -Destination $m.De -ErrorAction Stop; $n++ } catch {} }
    }
    Remove-Item -LiteralPath $r -Force
    Paso ('Listo! ' + $n + ' archivos volvieron al escritorio') 100
}

# ---------- Herramientas ----------
$tPunto = {
    Log ''
    Paso 'Creando un punto de restauración (una "foto" de Windows para volver atrás)' -1
    try { Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue } catch {}
    try { Poner-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' 'SystemRestorePointCreationFrequency' 0 'DWord' } catch {}
    try {
        Checkpoint-Computer -Description 'Optimizador de PC' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
        Log '   Si algo sale mal, podés volver a este punto desde "Restaurar sistema" de Windows.'
        Paso 'Listo! Punto de restauración creado' 100
    } catch {
        Log ('   No se pudo crear: ' + $_.Exception.Message)
        Paso 'No se pudo crear el punto de restauración' 100
    }
}
$tReparar = {
    Log ''
    Paso 'Paso 1 de 2: revisando la imagen de Windows (tarda bastante, no cierres)' -1
    $null = Correr 'dism.exe' '/Online /Cleanup-Image /RestoreHealth' -EnVivo
    Paso 'Paso 2 de 2: revisando los archivos de Windows' -1
    $null = Correr 'sfc.exe' '/scannow' -EnVivo
    Log '   Si encontró problemas, ya los reparó. Reiniciá la PC.'
    Paso 'Listo! Windows revisado' 100
}
$tDiscos = {
    Log ''
    Paso 'Revisando la salud de los discos' 40
    try {
        foreach ($d in @(Get-PhysicalDisk -ErrorAction Stop)) {
            $tipo = [string]$d.MediaType; if ($tipo -eq 'SSD') { $tipo = 'SSD (rápido)' } elseif ($tipo -eq 'HDD') { $tipo = 'HDD (disco común)' } else { $tipo = 'disco' }
            $salud = [string]$d.HealthStatus; if ($salud -eq 'Healthy') { $salud = 'Buena' } elseif ($salud -eq 'Warning') { $salud = 'Con advertencias: hacé copia de tus archivos' } elseif ($salud -eq 'Unhealthy') { $salud = 'MALA: hacé copia de tus archivos ya' }
            Log ('   ' + $d.FriendlyName + ' - ' + $tipo + ' - ' + (Tamano ([double]$d.Size)))
            Log ('      Salud: ' + $salud)
            try {
                $r = $d | Get-StorageReliabilityCounter -ErrorAction Stop
                if ($r.Temperature) { Log ('      Temperatura: ' + $r.Temperature + '°C') }
                if ($null -ne $r.Wear) { Log ('      Desgaste: ' + $r.Wear + '%  (0% = nuevo)') }
                if ($r.PowerOnHours) { Log ('      Horas de uso: ' + $r.PowerOnHours) }
            } catch {}
        }
    } catch { Log '   No se pudo leer la salud de los discos.' }
    Paso 'Listo! Mirá el resultado en el detalle' 100
}
$tReiniciarExplorador = {
    Log ''
    Paso 'Reiniciando el escritorio y la barra de tareas' 50
    Get-Process explorer -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 2
    if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
    Paso 'Listo! Escritorio reiniciado' 100
}
$tOpcionReg = {
    $a = $Arg
    Log ''
    Paso 'Aplicando la opción' 40
    Poner-Reg $a.Path $a.Name $a.Val $a.Tipo
    if ($a.Reinicio) {
        Paso 'Aplicando (reinicio el escritorio un momento)' 70
        Get-Process explorer -ErrorAction SilentlyContinue | Stop-Process -Force
        Start-Sleep -Seconds 2
        if (-not (Get-Process explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
    }
    Paso 'Listo! Opción aplicada' 100
}
$tBateriaPC = {
    Log ''
    Paso 'Armando el informe de batería' 50
    if (-not (Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue)) { Log '   Esta PC no tiene batería (es de escritorio).'; Paso 'Esta PC no tiene batería' 100; return }
    $dir = [System.IO.Path]::Combine([Environment]::GetFolderPath('MyDocuments'), 'Optimizador PC')
    $null = New-Item -ItemType Directory -Path $dir -Force
    $f = [System.IO.Path]::Combine($dir, 'Informe de bateria.html')
    $null = Correr 'powercfg.exe' ('/batteryreport /output "' + $f + '"')
    if (Test-Path -LiteralPath $f) { Start-Process $f; Log '   Fijate "Design capacity" (cuando era nueva) y "Full charge capacity" (ahora).' }
    Paso 'Listo! Informe abierto' 100
}
$tInformePC = {
    Log ''
    Paso 'Armando el informe de la PC' 30
    function Html-Seguro([string]$t) { return [System.Net.WebUtility]::HtmlEncode($t) }
    $filas = New-Object System.Collections.ArrayList
    function F2($k, $v) { if ($v) { [void]$filas.Add('<tr><td>' + (Html-Seguro $k) + '</td><td>' + (Html-Seguro ([string]$v)) + '</td></tr>') } }
    $os = Get-CimInstance Win32_OperatingSystem
    $cs = Get-CimInstance Win32_ComputerSystem
    F2 'Equipo' ($cs.Manufacturer + ' ' + $cs.Model)
    F2 'Windows' ($os.Caption + ' (' + $os.Version + ')')
    F2 'Procesador' ((Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim())
    F2 'Memoria RAM' ([string][Math]::Round($cs.TotalPhysicalMemory / 1GB) + ' GB')
    foreach ($v in @(Get-CimInstance Win32_VideoController)) { F2 'Placa de video' $v.Name }
    foreach ($d in @(Get-PhysicalDisk -ErrorAction SilentlyContinue)) { F2 'Disco' ($d.FriendlyName + ' - ' + $d.MediaType + ' - ' + (Tamano ([double]$d.Size)) + ' - salud: ' + $d.HealthStatus) }
    foreach ($u in @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3')) { F2 ('Unidad ' + $u.DeviceID) ((Tamano ([double]$u.FreeSpace)) + ' libres de ' + (Tamano ([double]$u.Size))) }
    $up = (Get-Date) - $os.LastBootUpTime
    F2 'Prendida sin reiniciar' ([string][int]$up.TotalDays + ' días y ' + $up.Hours + ' horas')
    $b = Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue
    if ($b) { F2 'Batería' ([string]$b.EstimatedChargeRemaining + '%') }
    $Sync.Progreso = 70
    $fecha = Get-Date -Format 'dd/MM/yyyy HH:mm'
    $html = '<!DOCTYPE html><html lang="es"><head><meta charset="utf-8"><title>Informe de la PC</title><style>body{background:#0f1117;color:#f2f3f7;font-family:Segoe UI,sans-serif;max-width:820px;margin:40px auto;padding:0 20px}h1{margin:0 0 4px}.sub{color:#a7aebd;margin-bottom:28px}.card{background:#191d26;border-radius:14px;padding:22px 26px}table{width:100%;border-collapse:collapse}td{padding:9px 0;border-bottom:1px solid #2c3242;vertical-align:top}td:first-child{color:#a7aebd;width:38%}@media print{body{background:#fff;color:#000}.card{background:#f3f3f6}}</style></head><body><h1>Informe de la PC</h1><div class="sub">' + (Html-Seguro $env:COMPUTERNAME) + ' &middot; hecho el ' + $fecha + '</div><div class="card"><table>' + ($filas -join '') + '</table></div></body></html>'
    $dir = [System.IO.Path]::Combine([Environment]::GetFolderPath('MyDocuments'), 'Optimizador PC')
    $null = New-Item -ItemType Directory -Path $dir -Force
    $f = [System.IO.Path]::Combine($dir, ('Informe de la PC ' + (Get-Date -Format 'yyyy-MM-dd HH.mm') + '.html'))
    [System.IO.File]::WriteAllText($f, $html, (New-Object System.Text.UTF8Encoding($true)))
    Start-Process $f
    Log ('   Guardado en: ' + $f)
    Log '   Para guardarlo como PDF: Ctrl + P y elegí "Guardar como PDF".'
    Paso 'Listo! Informe guardado' 100
}

# ---------- Programas instalados ----------
$tProgramas = {
    Log ''
    Paso 'Buscando los programas instalados' 30
    $res = New-Object System.Collections.ArrayList
    $vistos = @{}
    foreach ($r in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall') {
        foreach ($k in @(Get-ChildItem -LiteralPath $r -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
            if (-not $p.DisplayName -or -not $p.UninstallString -or $p.SystemComponent -eq 1 -or $p.ParentKeyName) { continue }
            if ($vistos.ContainsKey($p.DisplayName)) { continue }
            $vistos[$p.DisplayName] = 1
            $fecha = $null
            if ([string]$p.InstallDate -match '^\d{8}$') { try { $fecha = [DateTime]::ParseExact([string]$p.InstallDate, 'yyyyMMdd', $null) } catch {} }
            [void]$res.Add(@{ N = [string]$p.DisplayName; Pub = [string]$p.Publisher; B = ([double]$p.EstimatedSize * 1KB); F = $fecha; U = [string]$p.UninstallString })
        }
    }
    $Sync.Datos = @($res | Sort-Object @{ Expression = { $_.B }; Descending = $true })
    Paso ('Listo! ' + $res.Count + ' programas') 100
}
$tDesinstalar = {
    Log ''
    $i = 0
    foreach ($a in @($Arg)) {
        Paso ('Abriendo el desinstalador de ' + $a.N + ' (seguí los pasos en su ventana)') -1
        try { Start-Process -FilePath 'cmd.exe' -ArgumentList ('/c "' + $a.U + '"') -Wait -WindowStyle Hidden } catch { Log ('   No se pudo abrir: ' + $a.N) }
        $i++
    }
    Paso 'Listo! Desinstaladores terminados' 100
}

# ---------- Actualizar programas (winget) ----------
$tBuscarAct = {
    Log ''
    Paso 'Buscando actualizaciones de tus programas (puede tardar un minuto)' -1
    $wg = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $wg) { $Sync.Datos = @{ SinWinget = $true }; Log '   Falta "Instalador de aplicación" de Microsoft. Se instala gratis desde la Microsoft Store.'; Paso 'No se pudo buscar actualizaciones' 100; return }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $wg.Source
    $psi.Arguments = 'upgrade --include-unknown --accept-source-agreements --disable-interactivity'
    $psi.UseShellExecute = $false; $psi.RedirectStandardOutput = $true; $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $proc = [System.Diagnostics.Process]::Start($psi)
    $txt = $proc.StandardOutput.ReadToEnd(); $proc.WaitForExit()
    $lineas = @($txt -split "`r?`n" | ForEach-Object { ($_ -split "`r")[-1] })
    $res = New-Object System.Collections.ArrayList
    $cab = -1
    for ($i = 0; $i -lt $lineas.Count; $i++) { if ($lineas[$i] -match '\bId\b' -and $lineas[$i] -match 'Versi') { $cab = $i; break } }
    if ($cab -ge 0) {
        $h = $lineas[$cab]
        $cId = $h.IndexOf('Id'); $cVer = [regex]::Match($h, 'Versi').Index
        $mDisp = [regex]::Match($h, 'Disponible|Available'); $cDisp = $mDisp.Index
        $mOri = [regex]::Match($h, 'Origen|Source'); $cOri = $mOri.Index
        for ($i = $cab + 2; $i -lt $lineas.Count; $i++) {
            $l = $lineas[$i]
            if ($l.Length -lt $cDisp -or $l -match '^\d+ ') { continue }
            $nom = $l.Substring(0, [Math]::Min($cId, $l.Length)).Trim()
            $id = $l.Substring($cId, $cVer - $cId).Trim()
            $ver = $l.Substring($cVer, $cDisp - $cVer).Trim()
            $fin = $l.Length; if ($mOri.Success -and $cOri -lt $l.Length) { $fin = $cOri }
            $disp = $l.Substring($cDisp, $fin - $cDisp).Trim()
            if ($id -and $id -notmatch '\s') { [void]$res.Add(@{ N = $nom; Id = $id; V = $ver; D = $disp }) }
        }
    }
    $Sync.Datos = $res
    Paso ('Listo! ' + $res.Count + ' programas tienen actualización') 100
}
$tActualizar = {
    Log ''
    $wg = (Get-Command winget.exe -ErrorAction SilentlyContinue).Source
    $i = 0
    foreach ($a in @($Arg)) {
        Paso ('Actualizando ' + $a.N) ([int](100 * $i / @($Arg).Count))
        $r = (Correr $wg ('upgrade --id ' + $a.Id + ' -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity')) -join ' '
        if ($r -match '(?i)success|correctamente|instalado') { Log ('   Actualizado: ' + $a.N) } else { Log ('   Revisá: ' + $a.N + ' (puede que necesite cerrarlo o hacerlo a mano)') }
        $i++
    }
    Paso 'Listo! Actualizaciones terminadas' 100
}

# ---------- Modo liviano ----------
$tMemEspera = {
    Log ''
    Paso 'Liberando la memoria en espera' 30
    if (-not ('MemEspera' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class MemEspera {
    [DllImport("ntdll.dll")] static extern int NtSetSystemInformation(int clase, ref int info, int largo);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr proceso, int acceso, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool LookupPrivilegeValue(string sistema, string nombre, out long luid);
    [StructLayout(LayoutKind.Sequential, Pack = 1)] struct Priv { public int Cantidad; public long Luid; public int Atributos; }
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool AdjustTokenPrivileges(IntPtr token, bool todos, ref Priv nuevo, int largo, IntPtr previo, IntPtr devuelto);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    public static int Vaciar() {
        IntPtr token; OpenProcessToken(GetCurrentProcess(), 0x28, out token);
        Priv p = new Priv(); p.Cantidad = 1; p.Atributos = 2;
        LookupPrivilegeValue(null, "SeProfileSingleProcessPrivilege", out p.Luid);
        AdjustTokenPrivileges(token, false, ref p, 0, IntPtr.Zero, IntPtr.Zero);
        int orden = 4;
        return NtSetSystemInformation(80, ref orden, 4);
    }
}
'@
    }
    $antes = [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB, 1)
    $r = [MemEspera]::Vaciar()
    Start-Sleep -Milliseconds 600
    $despues = [math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory / 1MB, 1)
    if ($r -eq 0) {
        Log ('   Memoria libre: ' + $antes + ' GB  ->  ' + $despues + ' GB')
        Paso 'Listo! Memoria en espera liberada' 100
    } else {
        Log '   Windows no dejó liberarla esta vez. Probá de nuevo en un rato.'
        Paso 'No se pudo liberar' 100
    }
}
$tLiviano = {
    Log ''
    if ($Arg -eq 'on') {
        Paso 'Activando el modo liviano' 20
        foreach ($k in 'energia', 'visual', 'transp', 'fondoapps') { Activar-Ajuste $k; Log ('   ' + $NombresAjustes[$k] + ': activado') }
        Log '   Algunos efectos se notan del todo al reiniciar.'
        Paso 'Listo! Modo liviano activado' 100
    } else {
        Paso 'Desactivando el modo liviano' 20
        foreach ($k in 'energia', 'visual', 'transp', 'fondoapps') { Desactivar-Ajuste $k; Log ('   ' + $NombresAjustes[$k] + ': como antes') }
        Paso 'Listo! Modo liviano desactivado' 100
    }
}

# ---------- Liberar memoria ----------
$tLiberarMemoria = {
    Log ''
    Paso 'Liberando memoria' 20
    if (-not ('MemAyuda' -as [type])) {
        Add-Type 'using System; using System.Runtime.InteropServices; public static class MemAyuda { [DllImport("psapi.dll")] public static extern bool EmptyWorkingSet(IntPtr h); }'
    }
    $antes = [double](Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory * 1KB
    $i = 0; $ps = @(Get-Process -ErrorAction SilentlyContinue)
    foreach ($p in $ps) { try { [void][MemAyuda]::EmptyWorkingSet($p.Handle) } catch {}; $i++; if ($i % 20 -eq 0) { $Sync.Progreso = 20 + 70 * $i / $ps.Count } }
    Start-Sleep -Seconds 1
    $despues = [double](Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory * 1KB
    $g = [Math]::Max(0, $despues - $antes)
    Log ('   Se liberaron ' + (Tamano $g) + ' de memoria. No se cerró ningún programa.')
    Paso ('Listo! ' + (Tamano $g) + ' de memoria liberada') 100
}

# ---------- Prueba de rendimiento ----------
$tPruebaPC = {
    Log ''
    Paso 'Prueba del procesador' 5
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $x = 0.0
    for ($i = 1; $i -le 3000000; $i++) { $x += [Math]::Sqrt($i) }
    $sw.Stop()
    $cpuMs = $sw.Elapsed.TotalMilliseconds
    $pCpu = [int][Math]::Min(100, [Math]::Max(1, 100 * 1500 / $cpuMs))
    Log ('   Procesador: ' + [int]$cpuMs + ' ms  ->  ' + $pCpu + ' puntos')
    Paso 'Prueba del disco (escribe y lee un archivo de prueba)' 40
    $f = [System.IO.Path]::Combine($env:TEMP, 'prueba_optimizador.bin')
    $buf = New-Object byte[] (4MB)
    (New-Object Random).NextBytes($buf)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $fs = New-Object System.IO.FileStream($f, 'Create', 'Write', 'None', 4MB, 'WriteThrough')
    for ($i = 0; $i -lt 64; $i++) { $fs.Write($buf, 0, $buf.Length) }
    $fs.Flush(); $fs.Close(); $sw.Stop()
    $mbW = [int](256 / $sw.Elapsed.TotalSeconds)
    $Sync.Progreso = 70
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $fs = New-Object System.IO.FileStream($f, 'Open', 'Read', 'None', 4MB)
    while ($fs.Read($buf, 0, $buf.Length) -gt 0) { }
    $fs.Close(); $sw.Stop()
    $mbR = [int](256 / $sw.Elapsed.TotalSeconds)
    Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
    $pDisco = [int][Math]::Min(100, [Math]::Max(1, 100 * ($mbW + $mbR) / 3000))
    Log ('   Disco: escribe ' + $mbW + ' MB/s y lee ' + $mbR + ' MB/s  ->  ' + $pDisco + ' puntos')
    $os = Get-CimInstance Win32_OperatingSystem
    $libre = [double]$os.FreePhysicalMemory / [double]$os.TotalVisibleMemorySize
    $pMem = [int][Math]::Min(100, [Math]::Max(1, 100 * $libre / 0.5))
    Log ('   Memoria libre: ' + [int](100 * $libre) + '%  ->  ' + $pMem + ' puntos')
    $total = [int](($pCpu * 0.4) + ($pDisco * 0.35) + ($pMem * 0.25))
    Log ('   PUNTAJE TOTAL: ' + $total + ' de 100')
    $Sync.Datos = @{ Prueba = $true; Total = $total; Cpu = $pCpu; Disco = $pDisco; Mem = $pMem }
    Paso ('Listo! Puntaje: ' + $total + ' de 100') 100
}

# ---------- Servicios de Windows que casi nadie usa ----------
$tServicios = {
    Log ''
    Paso 'Revisando los servicios de Windows' 30
    $o = Leer-Originales
    $res = New-Object System.Collections.ArrayList
    foreach ($s in $ServiciosLista) {
        $sv = Get-Service -Name $s.N -ErrorAction SilentlyContinue
        if (-not $sv) { continue }
        $tipo = [string]$sv.StartType
        $nuestro = ($o.ContainsKey('servicios') -and $o['servicios'].ContainsKey($s.N))
        [void]$res.Add(@{ N = $s.N; T = $s.T; D = $s.D; Ojo = $s.Ojo; Apagado = ($tipo -eq 'Disabled'); Nuestro = $nuestro })
    }
    $Sync.Datos = $res
    Paso 'Listo!' 100
}
# $Arg = @{ Items; On (true = volver a encender) }
$tServiciosCambiar = {
    Log ''
    $o = Leer-Originales
    if (-not $o.ContainsKey('servicios')) { $o['servicios'] = @{} }
    foreach ($a in @($Arg.Items)) {
        try {
            if (-not $Arg.On) {
                $sv = Get-Service -Name $a.N -ErrorAction Stop
                if (-not $o['servicios'].ContainsKey($a.N)) { $o['servicios'][$a.N] = [string]$sv.StartType; Guardar-Originales $o }
                Stop-Service -Name $a.N -Force -ErrorAction SilentlyContinue
                Set-Service -Name $a.N -StartupType Disabled -ErrorAction Stop
                Log ('   Apagado: ' + $a.T)
            } else {
                $tipo = 'Manual'
                if ($o['servicios'].ContainsKey($a.N)) { $tipo = [string]$o['servicios'][$a.N] }
                if ($tipo -eq 'Disabled') { $tipo = 'Manual' }
                Set-Service -Name $a.N -StartupType $tipo -ErrorAction Stop
                if ($tipo -eq 'Automatic') { Start-Service -Name $a.N -ErrorAction SilentlyContinue }
                $o['servicios'].Remove($a.N)
                Log ('   Encendido otra vez: ' + $a.T)
            }
        } catch { Log ('   No se pudo cambiar: ' + $a.T) }
    }
    if ($o['servicios'].Count -eq 0) { $o.Remove('servicios') }
    Guardar-Originales $o
    Paso 'Listo! Servicios cambiados' 100
}

# ---------- Duplicados ----------
$tDuplicados = {
    Log ''
    Paso 'Buscando archivos repetidos (puede tardar unos minutos)' -1
    $carpetas = @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('MyDocuments'), [Environment]::GetFolderPath('MyPictures'), [Environment]::GetFolderPath('MyVideos'), [Environment]::GetFolderPath('MyMusic'), [System.IO.Path]::Combine($env:USERPROFILE, 'Downloads'))
    $porTam = @{}
    foreach ($c in $carpetas) {
        foreach ($f in @(Get-ChildItem -LiteralPath $c -Recurse -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -ge 100KB })) {
            $k = [string]$f.Length
            if (-not $porTam.ContainsKey($k)) { $porTam[$k] = New-Object System.Collections.ArrayList }
            if (-not ($porTam[$k] | Where-Object { $_.FullName -eq $f.FullName })) { [void]$porTam[$k].Add($f) }
        }
    }
    $candidatos = @($porTam.Values | Where-Object { $_.Count -gt 1 })
    $res = New-Object System.Collections.ArrayList
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $i = 0; $grupo = 0
    foreach ($g in $candidatos) {
        $porHash = @{}
        foreach ($f in $g) {
            try { $s = [System.IO.File]::OpenRead($f.FullName); $h = [BitConverter]::ToString($md5.ComputeHash($s)); $s.Close() } catch { continue }
            if (-not $porHash.ContainsKey($h)) { $porHash[$h] = New-Object System.Collections.ArrayList }
            [void]$porHash[$h].Add($f)
        }
        foreach ($lst in $porHash.Values) {
            if ($lst.Count -lt 2) { continue }
            $grupo++
            $orden = @($lst | Sort-Object LastWriteTime)
            for ($j = 0; $j -lt $orden.Count; $j++) {
                [void]$res.Add(@{ R = $orden[$j].FullName; B = [double]$orden[$j].Length; Gr = $grupo; Orig = ($j -eq 0) })
            }
        }
        $i++
        $Sync.Progreso = [int](100 * $i / [Math]::Max(1, $candidatos.Count))
    }
    $Sync.Datos = $res
    Paso ('Listo! ' + $grupo + ' archivos tienen copias repetidas') 100
}

# ---------- Qué ocupa el disco ----------
$tQueOcupa = {
    Log ''
    $raiz = [string]$Arg
    Paso ('Midiendo ' + $raiz + ' (puede tardar)') 1
    $res = New-Object System.Collections.ArrayList
    $hijos = @(Get-ChildItem -LiteralPath $raiz -Force -ErrorAction SilentlyContinue)
    $i = 0
    foreach ($h in $hijos) {
        if ($h.PSIsContainer) {
            if (($h.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $i++; continue }
            $Sync.Paso = 'Midiendo ' + $h.Name
            $b = Tamano-Carpeta $h.FullName
            [void]$res.Add(@{ R = $h.FullName; N = $h.Name; B = $b; Dir = $true })
        } else { [void]$res.Add(@{ R = $h.FullName; N = $h.Name; B = [double]$h.Length; Dir = $false }) }
        $i++
        $Sync.Progreso = 100 * $i / [Math]::Max(1, $hijos.Count)
    }
    $Sync.Datos = @{ Raiz = $raiz; Lista = @($res | Sort-Object @{ Expression = { $_.B }; Descending = $true }) }
    Paso 'Listo! Tocá una carpeta para ver adentro' 100
}

# ---------- Restos de programas desinstalados ----------
$tRestos = {
    Log ''
    Paso 'Buscando restos de programas que ya no están' -1
    $instalados = New-Object System.Collections.ArrayList
    foreach ($r in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall') {
        foreach ($k in @(Get-ChildItem -LiteralPath $r -ErrorAction SilentlyContinue)) {
            $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction SilentlyContinue
            foreach ($t in @($p.DisplayName, $p.Publisher, $p.InstallLocation)) { if ($t) { [void]$instalados.Add(([string]$t).ToLower()) } }
        }
    }
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) { try { if ($p.Path) { [void]$instalados.Add($p.Path.ToLower()) } } catch {} }
    $texto = $instalados -join '|'
    $protegidas = 'microsoft|windows|google|mozilla|nvidia|amd|intel|realtek|common files|internet explorer|packages|programs|temp|crashdumps|comms|connecteddevicesplatform|d3dscache|virtualstore|optimizadorpc|steam|epic|riot|discord|whatsapp|zoom|spotify|adobe|java|oracle|dotnet|npm|pip|code|history|cache|nuget|squirrel|elevateddiagnostics|peerdistrepub|ssh|gnupg'
    $res = New-Object System.Collections.ArrayList
    $limite = (Get-Date).AddDays(-365)
    $bases = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:APPDATA, $env:LOCALAPPDATA, $env:ProgramData)
    foreach ($b in $bases) {
        if (-not $b -or -not (Test-Path -LiteralPath $b)) { continue }
        foreach ($d in @(Get-ChildItem -LiteralPath $b -Directory -Force -ErrorAction SilentlyContinue)) {
            $n = $d.Name.ToLower()
            if ($n -match $protegidas -or $n.Length -lt 4) { continue }
            if ($texto.Contains($n) -or $texto.Contains($d.FullName.ToLower())) { continue }
            if ($d.LastWriteTime -gt $limite) { continue }
            $tam = Tamano-Carpeta $d.FullName
            if ($tam -lt 5MB) { continue }
            [void]$res.Add(@{ R = $d.FullName; N = $d.Name; B = $tam; F = $d.LastWriteTime })
        }
    }
    $Sync.Datos = @($res | Sort-Object @{ Expression = { $_.B }; Descending = $true })
    Paso ('Listo! ' + $res.Count + ' carpetas para revisar') 100
}
$tPapeleraCarpetas = {
    Log ''
    Paso 'Mandando las carpetas a la papelera' 10
    foreach ($a in @($Arg)) {
        try { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($a.R, 'OnlyErrorDialogs', 'SendToRecycleBin'); Log ('   A la papelera: ' + $a.N) } catch { Log ('   No se pudo: ' + $a.N) }
    }
    Log '   Si algo deja de andar, recuperá la carpeta desde la papelera.'
    Paso 'Listo! Carpetas en la papelera' 100
}

# ---------- Limpieza automática semanal ----------
$tAutoLimpieza = {
    Log ''
    $nombre = 'OptimizadorPC-LimpiezaSemanal'
    if ($Arg -eq 'on') {
        Paso 'Programando la limpieza semanal' 40
        $script = [System.IO.Path]::Combine($CarpetaDatos, 'limpieza_semanal.ps1')
        $contenido = @'
function Vaciar($d, $f = '*') { if (-not (Test-Path -LiteralPath $d)) { return }; Get-ChildItem -LiteralPath $d -Filter $f -Recurse -Force -File -ErrorAction SilentlyContinue | ForEach-Object { try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop } catch {} } }
Vaciar $env:TEMP
Vaciar "$env:windir\Temp"
Vaciar "$env:LOCALAPPDATA\Microsoft\Windows\Explorer" 'thumbcache_*.db'
foreach ($d in "$env:LOCALAPPDATA\D3DSCache", "$env:LOCALAPPDATA\NVIDIA\DXCache", "$env:LOCALAPPDATA\NVIDIA\GLCache", "$env:LOCALAPPDATA\AMD\DxCache", "$env:ProgramData\Microsoft\Windows\WER\ReportArchive", "$env:ProgramData\Microsoft\Windows\WER\ReportQueue", "$env:LOCALAPPDATA\CrashDumps") { Vaciar $d }
net stop wuauserv /y | Out-Null; Vaciar "$env:windir\SoftwareDistribution\Download"; net start wuauserv | Out-Null
'@
        [System.IO.File]::WriteAllText($script, $contenido, (New-Object System.Text.UTF8Encoding($true)))
        try {
            $acc = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $script + '"')
            $trg = New-ScheduledTaskTrigger -Weekly -DaysOfWeek Sunday -At '13:00'
            $pri = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Highest
            $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
            $null = Register-ScheduledTask -TaskName $nombre -Action $acc -Trigger $trg -Principal $pri -Settings $set -Force
            Log '   Todos los domingos a la tarde (o la próxima vez que prendas la PC) se borran los temporales solos.'
            Paso 'Listo! Limpieza semanal activada' 100
        } catch { Log ('   No se pudo programar: ' + $_.Exception.Message); Paso 'No se pudo activar' 100 }
    } else {
        Paso 'Quitando la limpieza semanal' 40
        try { Unregister-ScheduledTask -TaskName $nombre -Confirm:$false -ErrorAction Stop } catch {}
        Paso 'Listo! Limpieza semanal desactivada' 100
    }
}

# ---------- Detectar juegos solos ----------
$tDetectarJuegos = {
    Log ''
    Paso 'Buscando tus juegos de Steam, Epic y Riot' -1
    $encontrados = New-Object System.Collections.ArrayList
    $malo = 'unins|crash|setup|redist|vc_|vcredist|dxsetup|helper|report|launcher|update|installer|dotnet|cefprocess|easyanticheat|battleye|ue4prereq|uninstall|editor|unittest|vconsole|console|server|benchmark|config|tool|sdk|compiler|webhelper|overlay|^ai\.exe$'
    function Mejor-Exe([string]$dir) {
        $ex = @(Get-ChildItem -LiteralPath $dir -Filter '*.exe' -Recurse -Depth 3 -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch $malo })
        if ($ex.Count -eq 0) { return $null }
        return ($ex | Sort-Object Length -Descending | Select-Object -First 1).FullName
    }
    # Steam
    $steam = Leer-Reg 'HKCU:\Software\Valve\Steam' 'SteamPath'
    if ($steam) {
        $libs = @(($steam -replace '/', '\'))
        $vdf = [System.IO.Path]::Combine(($steam -replace '/', '\'), 'steamapps\libraryfolders.vdf')
        if (Test-Path -LiteralPath $vdf) { foreach ($m in [regex]::Matches([System.IO.File]::ReadAllText($vdf), '"path"\s+"([^"]+)"')) { $libs += ($m.Groups[1].Value -replace '\\\\', '\') } }
        foreach ($l in ($libs | Select-Object -Unique)) {
            foreach ($acf in @(Get-ChildItem -LiteralPath ([System.IO.Path]::Combine($l, 'steamapps')) -Filter 'appmanifest_*.acf' -ErrorAction SilentlyContinue)) {
                $t = [System.IO.File]::ReadAllText($acf.FullName)
                if ($t -match '"installdir"\s+"([^"]+)"') {
                    $carp = $matches[1]
                    if ($carp -match '(?i)Steamworks|Redist|Proton|SteamVR|SDK|Dedicated Server|Soundtrack|Runtime|Wallpaper Engine|Source Filmmaker|Tools') { continue }
                    if ($t -match '"name"\s+"([^"]+)"' -and $matches[1] -match '(?i)SDK|Dedicated Server|Soundtrack|Redistributable|Runtime|Tools|Editor|Demo$') { continue }
                    $dir = [System.IO.Path]::Combine($l, 'steamapps\common', $carp)
                    if (Test-Path -LiteralPath $dir) { $e = Mejor-Exe $dir; if ($e) { [void]$encontrados.Add($e); Log ('   Steam: ' + $carp) } }
                }
            }
        }
    }
    # Epic
    $man = "$env:ProgramData\Epic\EpicGamesLauncher\Data\Manifests"
    foreach ($it in @(Get-ChildItem -LiteralPath $man -Filter '*.item' -ErrorAction SilentlyContinue)) {
        try {
            $j = [System.IO.File]::ReadAllText($it.FullName) | ConvertFrom-Json
            $e = [System.IO.Path]::Combine($j.InstallLocation, $j.LaunchExecutable)
            if (Test-Path -LiteralPath $e) { [void]$encontrados.Add($e); Log ('   Epic: ' + $j.DisplayName) }
        } catch {}
    }
    # Riot y otros conocidos
    foreach ($e in 'C:\Riot Games\VALORANT\live\ShooterGame\Binaries\Win64\VALORANT-Win64-Shipping.exe', 'C:\Riot Games\League of Legends\Game\League of Legends.exe') {
        if (Test-Path -LiteralPath $e) { [void]$encontrados.Add($e); Log ('   Riot: ' + [System.IO.Path]::GetFileNameWithoutExtension($e)) }
    }
    $Sync.Datos = @($encontrados | Select-Object -Unique)
    Paso ('Listo! Se encontraron ' + @($Sync.Datos).Count + ' juegos') 100
}

# ---------- Drivers de la placa de video ----------
$tDriversGPU = {
    Log ''
    Paso 'Revisando los drivers de la placa de video' 40
    $links = @()
    foreach ($v in @(Get-CimInstance Win32_VideoController)) {
        $fecha = $null; try { $fecha = $v.DriverDate } catch {}
        $dias = -1; if ($fecha) { $dias = [int]((Get-Date) - $fecha).TotalDays }
        Log ('   ' + $v.Name)
        Log ('      Versión: ' + $v.DriverVersion)
        if ($dias -ge 0) {
            Log ('      Del: ' + $fecha.ToString('dd/MM/yyyy') + ' (hace ' + $dias + ' días)')
            if ($dias -gt 180) { Log '      Están viejos: conviene actualizarlos para más FPS y menos errores.' } else { Log '      Están bastante al día.' }
        }
        if ($v.Name -match 'NVIDIA') { $links += 'https://www.nvidia.com/es-la/geforce/drivers/' }
        elseif ($v.Name -match 'AMD|Radeon') { $links += 'https://www.amd.com/es/support/download/drivers.html' }
        elseif ($v.Name -match 'Intel') { $links += 'https://www.intel.la/content/www/xl/es/support/detect.html' }
    }
    $Sync.Datos = @{ Links = @($links | Select-Object -Unique) }
    Paso 'Listo! Mirá el resultado en el detalle' 100
}

# ---------- Quién está conectado a mi red ----------
$tMiRed = {
    Log ''
    Paso 'Buscando aparatos conectados a tu red' 5
    $cfg = Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object { $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } | Select-Object -First 1
    if (-not $cfg) { Log '   No hay una red activa.'; $Sync.Datos = @(); Paso 'No se encontró la red' 100; return }
    $miIp = [string]$cfg.IPv4Address.IPAddress
    $gw = [string]$cfg.IPv4DefaultGateway.NextHop
    $base = $miIp.Substring(0, $miIp.LastIndexOf('.') + 1)
    $tareas = @()
    for ($i = 1; $i -le 254; $i++) { $p = New-Object System.Net.NetworkInformation.Ping; $tareas += , @(($base + $i), $p.SendPingAsync(($base + $i), 700)) }
    $vivos = @{}
    $n = 0
    foreach ($t in $tareas) {
        try { if ($t[1].Wait(1500) -and $t[1].Result.Status -eq 'Success') { $vivos[$t[0]] = 1 } } catch {}
        $n++; if ($n % 25 -eq 0) { $Sync.Progreso = 5 + 60 * $n / 254 }
    }
    Paso 'Viendo quién es quién' 70
    $vecinos = @(Get-NetNeighbor -InterfaceIndex $cfg.InterfaceIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -like ($base + '*') -and $_.LinkLayerAddress -and $_.LinkLayerAddress -ne '00-00-00-00-00-00' -and $_.LinkLayerAddress -ne 'FF-FF-FF-FF-FF-FF' })
    $ips = @{}
    foreach ($v in $vecinos) { $ips[$v.IPAddress] = $v.LinkLayerAddress }
    foreach ($k in $vivos.Keys) { if (-not $ips.ContainsKey($k)) { $ips[$k] = '' } }
    $ips[$miIp] = ''
    # Memoria de marcas ya averiguadas, para que la próxima vez sea al toque
    $cacheDir = [IO.Path]::Combine($env:LOCALAPPDATA, 'OptimizadorPC'); [void][IO.Directory]::CreateDirectory($cacheDir)
    $cacheFile = [IO.Path]::Combine($cacheDir, 'marcas.json')
    $cache = @{}
    try { if (Test-Path -LiteralPath $cacheFile) { $o = Get-Content -LiteralPath $cacheFile -Raw -ErrorAction Stop | ConvertFrom-Json; foreach ($pp in $o.PSObject.Properties) { $cache[$pp.Name] = [string]$pp.Value } } } catch {}
    $res = New-Object System.Collections.ArrayList
    $total = @($ips.Keys).Count; $hechos = 0
    foreach ($ip in $ips.Keys) {
        $hechos++
        $Sync.Progreso = [int](70 + 28 * $hechos / [Math]::Max(1, $total))
        $nom = ''
        try { $tk = [System.Net.Dns]::GetHostEntryAsync($ip); if ($tk.Wait(700)) { $nom = [string]$tk.Result.HostName } } catch {}
        if ($nom) { $nom = $nom.Split('.')[0]; if ($nom -match '^[0-9\.]+$') { $nom = '' } }
        $mac = [string]$ips[$ip]
        $priv = $false
        if ($mac -and $mac.Length -ge 2 -and ([Convert]::ToInt32($mac.Substring(0, 2), 16) -band 2)) { $priv = $true }
        $marca = ''
        if ($mac -and $mac.Length -ge 8 -and -not $priv) {
            $oui = $mac.Substring(0, 8).ToUpper()
            if ($cache.ContainsKey($oui)) { $marca = $cache[$oui] }
            else {
                Paso ('Viendo la marca de ' + $ip) ([int]$Sync.Progreso)
                try { $marca = [string](Invoke-RestMethod -Uri ('https://api.macvendors.com/' + $oui) -TimeoutSec 5 -ErrorAction Stop) }
                catch {
                    $cod = 0; try { $cod = [int]$_.Exception.Response.StatusCode.value__ } catch {}
                    if ($cod -eq 429) { Start-Sleep -Milliseconds 1500; try { $marca = [string](Invoke-RestMethod -Uri ('https://api.macvendors.com/' + $oui) -TimeoutSec 5 -ErrorAction Stop) } catch {} }
                }
                if ($marca) { $cache[$oui] = $marca }
                Start-Sleep -Milliseconds 1100
            }
        }
        $tipo = 'Aparato'
        if ($ip -eq $miIp) { $tipo = 'Esta PC' } elseif ($ip -eq $gw) { $tipo = 'Router' }
        [void]$res.Add(@{ Ip = $ip; Mac = $mac; Nom = $nom; Marca = $marca; Tipo = $tipo; Priv = $priv; Orden = [int]($ip.Split('.')[-1]) })
    }
    try { ($cache | ConvertTo-Json) | Set-Content -LiteralPath $cacheFile -Encoding UTF8 -ErrorAction SilentlyContinue } catch {}
    $Sync.Datos = @($res | Sort-Object { $_.Orden })
    Log ('   Se encontraron ' + $res.Count + ' aparatos. Si hay alguno que no reconocés, cambiá la contraseña del WiFi.')
    Paso ('Listo! ' + $res.Count + ' aparatos en tu red') 100
}

# ---------- Qué usa internet (en vivo) ----------
$tNetUso = {
    Log ''
    Paso 'Viendo qué programas usan internet' 25
    $conns = @()
    try { $conns += @(Get-NetTCPConnection -State Established -ErrorAction SilentlyContinue) } catch {}
    try { $conns += @(Get-NetTCPConnection -State SynSent -ErrorAction SilentlyContinue) } catch {}
    $porPid = @{}
    foreach ($con in $conns) {
        $ra = [string]$con.RemoteAddress
        if ($ra -eq '127.0.0.1' -or $ra -eq '::1' -or $ra -eq '0.0.0.0' -or $ra -eq '::' -or $ra -like 'fe80:*') { continue }
        $pd = [int]$con.OwningProcess
        if ($pd -le 4) { continue }
        if (-not $porPid.ContainsKey($pd)) { $porPid[$pd] = @{ N = 0; Hosts = @{} } }
        $porPid[$pd].N++
        $porPid[$pd].Hosts[$ra] = 1
    }
    $res = New-Object System.Collections.ArrayList
    foreach ($pd in $porPid.Keys) {
        $nombre = ''; $ruta = ''
        try { $p = Get-Process -Id $pd -ErrorAction Stop; $nombre = [string]$p.ProcessName; try { $ruta = [string]$p.Path } catch {} } catch {}
        if (-not $nombre) { continue }
        $esSis = ($nombre -match '^(svchost|System|Idle|lsass|services|wininit|csrss|smss|winlogon|dwm|MemCompression|RuntimeBroker|SearchHost|SearchApp|conhost|dasHost|spoolsv)$')
        [void]$res.Add(@{ PD = $pd; N = $nombre; Ruta = $ruta; Con = $porPid[$pd].N; Hosts = $porPid[$pd].Hosts.Count; Sis = $esSis })
    }
    $cortados = 0
    try { $cortados = @(Get-NetFirewallRule -DisplayName 'Optimizador bloqueo:*' -ErrorAction SilentlyContinue).Count } catch {}
    $Sync.Datos = @{ Lista = @($res | Sort-Object @{ Expression = { $_.Con }; Descending = $true }); Cortados = [int]($cortados / 2) }
    Paso ('Listo! ' + $res.Count + ' programas usando internet') 100
}
$tNetCortar = {
    Log ''
    $arch = @($Arg); $i = 0
    foreach ($a in $arch) {
        $i++
        Paso ('Cortando internet a ' + $a.N + ' (' + $i + ' de ' + $arch.Count + ')') ([int](100 * $i / [Math]::Max(1, $arch.Count)))
        if (-not $a.Ruta) { Log ('   No se pudo con ' + $a.N + ' (no tiene una ubicación clara)'); continue }
        $disp = 'Optimizador bloqueo: ' + $a.N
        try {
            $null = New-NetFirewallRule -DisplayName $disp -Direction Outbound -Program $a.Ruta -Action Block -Profile Any -ErrorAction Stop
            $null = New-NetFirewallRule -DisplayName $disp -Direction Inbound -Program $a.Ruta -Action Block -Profile Any -ErrorAction Stop
            Log ('   Internet cortado: ' + $a.N)
        } catch { Log ('   No se pudo cortar: ' + $a.N) }
    }
    Paso 'Listo! Internet cortado' 100
}
$tNetReactivar = {
    Log ''
    Paso 'Reactivando el internet de los programas' 40
    try { Get-NetFirewallRule -DisplayName 'Optimizador bloqueo:*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule -ErrorAction SilentlyContinue } catch {}
    Paso 'Listo! Internet reactivado' 100
}
$tNetCerrar = {
    Log ''
    $arch = @($Arg); $i = 0
    foreach ($a in $arch) {
        $i++
        Paso ('Cerrando ' + $a.N + ' (' + $i + ' de ' + $arch.Count + ')') ([int](100 * $i / [Math]::Max(1, $arch.Count)))
        try { Stop-Process -Id $a.PD -Force -ErrorAction Stop; Log ('   Cerrado: ' + $a.N) } catch { Log ('   No se pudo cerrar: ' + $a.N) }
    }
    Paso 'Listo! Programas cerrados' 100
}

# ---------- Apps que vienen con Windows ----------
$tAppsWin = {
    Log ''
    Paso 'Buscando apps de Windows que se pueden quitar' 40
    $res = New-Object System.Collections.ArrayList
    $inst = @(Get-AppxPackage -ErrorAction SilentlyContinue)
    foreach ($a in $AppsWindows) {
        $p = $inst | Where-Object { $_.Name -eq $a.P } | Select-Object -First 1
        if ($p) { [void]$res.Add(@{ P = $a.P; N = $a.N; Ojo = $a.Ojo; Full = $p.PackageFullName }) }
    }
    $Sync.Datos = $res
    Paso ('Listo! ' + $res.Count + ' apps se pueden quitar') 100
}
$tAppsWinQuitar = {
    Log ''
    Paso 'Quitando apps de Windows' 10
    $i = 0
    foreach ($a in @($Arg)) {
        try { Remove-AppxPackage -Package $a.Full -ErrorAction Stop; Log ('   Quitada: ' + $a.N) } catch { Log ('   No se pudo quitar: ' + $a.N) }
        $i++; $Sync.Progreso = 10 + 90 * $i / @($Arg).Count
    }
    Log '   Si alguna te hace falta, la volvés a instalar gratis desde la Microsoft Store.'
    Paso 'Listo! Apps quitadas' 100
}

# ---------- Revisión de seguridad ----------
$tSeguridad = {
    Log ''
    Paso 'Revisando la seguridad de la PC' 20
    $res = New-Object System.Collections.ArrayList
    function Item($t, $ok, $det) { [void]$res.Add(@{ T = $t; Ok = $ok; Det = $det }) }
    $av = @()
    try { $av = @(Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop) } catch {}
    $activo = $false; $nombres = @()
    foreach ($x in $av) { $nombres += $x.displayName; $estado = [int]$x.productState; if ((($estado -shr 12) -band 0xF) -eq 1) { $activo = $true } }
    if ($av.Count -eq 0) { Item 'Antivirus' $null 'No se pudo revisar' } else { Item 'Antivirus' $activo (($nombres -join ', ') + $(if ($activo) { ': prendido' } else { ': APAGADO' })) }
    try {
        $mp = Get-MpComputerStatus -ErrorAction Stop
        if ($mp.AntivirusEnabled) {
            $d = [int]((Get-Date) - $mp.AntivirusSignatureLastUpdated).TotalDays
            Item 'Antivirus al día' ($d -le 7) ('Actualizado hace ' + $d + ' días')
            $ua = $mp.QuickScanEndTime
            if ($ua) { $du = [int]((Get-Date) - $ua).TotalDays; Item 'Último análisis' ($du -le 14) ('Hace ' + $du + ' días') }
        }
    } catch {}
    $Sync.Progreso = 50
    try {
        $fw = @(Get-NetFirewallProfile -ErrorAction Stop)
        $apag = @($fw | Where-Object { -not $_.Enabled } | ForEach-Object { $_.Name })
        if ($apag.Count -eq 0) { Item 'Firewall' $true 'Prendido' } else { Item 'Firewall' $false ('Apagado en: ' + ($apag -join ', ')) }
    } catch { Item 'Firewall' $null 'No se pudo revisar' }
    try {
        $hf = Get-HotFix -ErrorAction Stop | Where-Object { $_.InstalledOn } | Sort-Object InstalledOn -Descending | Select-Object -First 1
        $d = [int]((Get-Date) - $hf.InstalledOn).TotalDays
        Item 'Windows actualizado' ($d -le 45) ('Última actualización hace ' + $d + ' días')
    } catch { Item 'Windows actualizado' $null 'No se pudo revisar' }
    $uac = Leer-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' 'EnableLUA'
    Item 'Control de cuentas (UAC)' ($uac -ne 0) $(if ($uac -ne 0) { 'Prendido: Windows te pregunta antes de cambios importantes' } else { 'Apagado: cualquier programa puede cambiar todo' })
    $pend = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
    Item 'Reinicio pendiente' (-not $pend) $(if ($pend) { 'Hay actualizaciones esperando que reinicies' } else { 'No hace falta reiniciar' })
    $Sync.Datos = $res
    Paso 'Listo! Revisión terminada' 100
}
$tAnalizar = {
    Log ''
    Paso 'Analizando la PC con el antivirus de Windows (análisis rápido)' -1
    try { Start-MpScan -ScanType QuickScan -ErrorAction Stop; Log '   Análisis terminado. Si encontró algo, Windows te avisa.' } catch { Log '   No se pudo usar el antivirus de Windows (quizás usás otro antivirus).' }
    Paso 'Listo! Análisis terminado' 100
}

# ---------- Deshacer ----------
# $Arg = claves a deshacer
$tDeshacer = {
    Log ''
    Paso 'Deshaciendo los cambios elegidos' 20
    foreach ($k in @($Arg)) {
        switch ($k) {
            'dns' { $o = Leer-Originales; if ($o.ContainsKey('dns')) { foreach ($a in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)) { $c = [string]$a.ifIndex; if ($o['dns'].ContainsKey($c)) { try { if ($o['dns'][$c] -eq '__dhcp__') { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses } else { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses @($o['dns'][$c] -split '[, ]+' | Where-Object { $_ }) } } catch {} } }; $o.Remove('dns'); Guardar-Originales $o }; Log '   DNS: automático' }
            'bloqueo' { Desbloquear-Dominios $null 'OptimizadorPC'; Log '   Páginas: todas desbloqueadas' }
            'conc' {
                $ruta = [System.IO.Path]::Combine($CarpetaDatos, 'concentracion.json')
                Desbloquear-Dominios $null 'OptimizadorPC-Concentracion'
                try { if (([System.IO.File]::ReadAllText($ruta) | ConvertFrom-Json).Toast) { Desactivar-Ajuste 'toast' } } catch {}
                Remove-Item -LiteralPath $ruta -Force -ErrorAction SilentlyContinue
                try { Unregister-ScheduledTask -TaskName 'OptimizadorPC-FinConcentracion' -Confirm:$false -ErrorAction SilentlyContinue } catch {}
                Log '   Concentración: terminada'
            }
            'autolimpieza' { try { Unregister-ScheduledTask -TaskName 'OptimizadorPC-LimpiezaSemanal' -Confirm:$false -ErrorAction SilentlyContinue } catch {}; Log '   Limpieza semanal: desactivada' }
            'servicios' { Desactivar-Ajuste 'servicios'; Log '   Servicios de Windows: encendidos como antes' }
            default { Desactivar-Ajuste $k; if ($NombresAjustes.ContainsKey($k)) { Log ('   ' + $NombresAjustes[$k] + ': como antes') } }
        }
    }
    Paso 'Listo! Cambios deshechos' 100
}

# ---------- Optimización completa ----------
$tCompleta = {
    Log ''
    $antes = Libre-C
    Log ('------------- ANTES: ' + (Tamano $antes) + ' libres en C: -------------')
    Paso 'Paso 1 de 5: creando un punto de restauración (por seguridad)' -1
    try { Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction SilentlyContinue } catch {}
    try { Poner-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' 'SystemRestorePointCreationFrequency' 0 'DWord'; Checkpoint-Computer -Description 'Optimizador de PC (antes de optimizar)' -RestorePointType MODIFY_SETTINGS -ErrorAction Stop; Log '   Punto de restauración creado.' } catch { Log '   No se pudo crear el punto de restauración (sigo igual).' }
    Paso 'Paso 2 de 5: borrando archivos temporales' 20
    foreach ($k in 'temp', 'wu', 'miniaturas', 'shaders', 'errores') {
        $c = $CatsLimpieza | Where-Object { $_.K -eq $k } | Select-Object -First 1
        if ($k -eq 'wu') { $null = Correr 'net.exe' 'stop wuauserv /y'; $null = Correr 'net.exe' 'stop bits /y' }
        $f = '*'; if ($c.Filtro) { $f = $c.Filtro }
        [double]$lib = 0
        foreach ($d in (Resolver-Dirs $c.Dirs)) { $lib += Vaciar-Carpeta $d $f }
        if ($k -eq 'wu') { $null = Correr 'net.exe' 'start wuauserv'; $null = Correr 'net.exe' 'start bits' }
        Log ('   ' + $c.N + ': ' + (Tamano $lib))
    }
    Paso 'Paso 3 de 5: máximo rendimiento y modo juego' 60
    foreach ($k in 'energia', 'gamemode', 'dvr') { Activar-Ajuste $k; Log ('   ' + $NombresAjustes[$k] + ': activado') }
    Paso 'Paso 4 de 5: mejorando la conexión' 75
    $null = Correr 'ipconfig.exe' '/flushdns'
    Paso 'Paso 5 de 5: optimizando el disco' 85
    # Primero se fija qué disco es: a un SSD NUNCA se lo desfragmenta
    $tipo = ''
    try {
        $num = (Get-Partition -DriveLetter ($env:SystemDrive.TrimEnd(':')) -ErrorAction Stop).DiskNumber
        $tipo = [string](Get-PhysicalDisk -ErrorAction Stop | Where-Object { [string]$_.DeviceId -eq [string]$num } | Select-Object -First 1).MediaType
    } catch {}
    if ($tipo -eq 'SSD') {
        $null = Correr 'defrag.exe' "$env:SystemDrive /L"
        Log '   Tu disco es SSD: solo se le avisó qué espacio está libre (no se desfragmenta).'
    } elseif ($tipo -eq 'HDD') {
        $null = Correr 'defrag.exe' "$env:SystemDrive /O"
        Log '   Tu disco es HDD: se juntaron los pedacitos de los archivos para que lea más rápido.'
    } else {
        Log '   No se pudo saber qué tipo de disco es, así que por seguridad no se tocó.'
    }
    $despues = Libre-C
    $ganado = [Math]::Max(0, $despues - $antes)
    Log ('------------- DESPUÉS: ' + (Tamano $despues) + ' libres (+' + (Tamano $ganado) + ') -------------')
    Log 'Todo lo que se activó está en Resumen > "Cambios activos", por si querés deshacer algo.'
    $Sync.Datos = @{ Tipo = 'Optimización completa'; Liberado = $ganado }
    Paso 'Listo! Optimización completa terminada' 100
}

$tRestaurarTodo = {
    Log ''
    Paso 'Volviendo todo como estaba' 10
    $o = Leer-Originales
    foreach ($k in @($o.Keys)) {
        if ($k -eq 'dns') { continue }
        Desactivar-Ajuste $k
        if ($NombresAjustes.ContainsKey($k)) { Log ('   ' + $NombresAjustes[$k] + ': como antes') }
    }
    $o = Leer-Originales
    if ($o.ContainsKey('dns')) {
        foreach ($a in @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue)) { $c = [string]$a.ifIndex; if ($o['dns'].ContainsKey($c)) { try { if ($o['dns'][$c] -eq '__dhcp__') { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses } else { Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses @($o['dns'][$c] -split '[, ]+' | Where-Object { $_ }) } } catch {} } }
        $o.Remove('dns'); Guardar-Originales $o; Log '   DNS: automático'
    }
    Desbloquear-Dominios $null 'OptimizadorPC-Concentracion'
    Remove-Item -LiteralPath ([System.IO.Path]::Combine($CarpetaDatos, 'concentracion.json')) -Force -ErrorAction SilentlyContinue
    try { Unregister-ScheduledTask -TaskName 'OptimizadorPC-FinConcentracion' -Confirm:$false -ErrorAction SilentlyContinue } catch {}
    Log '   Las páginas que bloqueaste a mano siguen bloqueadas (se quitan en Internet > Bloquear webs).'
    Paso 'Listo! Todo volvió a como estaba. Reiniciá la PC para que se note del todo.' 100
}


# ==========================================================
#   Colores y letras
# ==========================================================
function Color([string]$h) { return [System.Drawing.ColorTranslator]::FromHtml($h) }
$cFondo = Color '#071230'
$cLateral = Color '#050d26'
$cPanel = Color '#152a63'
$cPanel2 = Color '#1d3576'
$cHover = Color '#244084'
$cBorde = Color '#38549f'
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
$fTitulo = New-Object System.Drawing.Font('Segoe UI Light', 18)
$fGrande = New-Object System.Drawing.Font('Segoe UI Semibold', 17)
$fEnorme = New-Object System.Drawing.Font('Segoe UI Semibold', 30)
$fLog = New-Object System.Drawing.Font('Consolas', 9)
$fIconos = $null
try {
    $hay = (New-Object System.Drawing.Text.InstalledFontCollection).Families | Where-Object { $_.Name -eq 'Segoe MDL2 Assets' }
    if ($hay) { $fIconos = New-Object System.Drawing.Font('Segoe MDL2 Assets', 14) }
} catch {}
# === Iconos HugeIcons (trazos, licencia MIT) embebidos en base64 ===
$IconosB64 = @{
    'inicio' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAEAUlEQVR4nO2aTWxNQRTHz/gMlaCIYCNY+EwaHyFIWIiwqdBgZ0HSiI2lBRsLSSUiESuJzw1qIyQ2LGwlSNT3oiykJRFR9dkq72czmtfjzn33Y+69fXp/yUvevDf3nP85b+67c2ZGpKSkZCRjinAKjBGRpSIyx37ULSJPjDG/i9CTG8AK4CLwmX/pBS4Ay4vW6R1gNtAOVAIC11SAK8CsonV7AdgJfIgQuKYHaC1af2KARuBaSIBvgVv29S6kXzswteh4YmHv9deOgO4DW4BRVf1HAVvtd0G8BlYUG1VEgD3A94AgfgCHqgMPuNYArcC3gOv7gIP5RhMDYCJwKeRXXxTD1mLggcPWJWBittHEBFgAdDgEnwHGJbA5Bmhz2HweJ6GZAjTbf2zNZ2CXB/u7HfOGHqDZTxTJhI0Gjjme7U+BhR59LbQ2NRWrYbQvX1EFTQfuOIbnZaAhA58N1nYQd4Dpvn26hCxzPOIGgEM5+G8F+gP8v8n8UQm0AF8CnHcB6zJ1PlTHOutT8wVoycKhAY467ve7wEzvTmtrmml9aypWq59K1wZ/3nHvnbalbSHYR+Vph7ZzXpIAnAww3gfs9RKFB4B9jv+FE2kNbwwY9u+BDd7UewJYG1BUVYBNSQ0a4IUy2AXM867eE8B8oFtpfpHoVgDWK0MD9VCRASut1mrWuvo7KzMR2a7aV40xD/1JzQZjzAMRaVcf61gGCUvAEtW+nk5artxQbR3LIGEJmK/aL9NpypXnqr3A1TEsAbrm/phOU670qPYEV8ewBOga/mc6TbmitY53dYyTgIF0mnJFJ8C5IPO/jgD9Y3lJwH85ApwzJIAhHY0pZB8xKVH1h42AEUGZgKIFFE2ZgKIFFE2ZgJDvhjxGvC0y5kDABmzF1TdyAupstHhJgL6obkZAVgkY8SNgxCXgl2qPTacpV/RusfP8YVgCelV7cjpNuaIPVX1ydQxLgF4Cq6eTWlqrczkvLAF6Xa2eE6BjGSTOCJiWTlOuNKp2ogR0q/bwOJQUjcWqrWMZJCwBj1Xbub00DNFaO2JbsGf1qvkBzPAmMSPswYk+pT3ZgS3gpTJ01rtiz9iDEdXoXaJYxg7wL23AsJsUAWOB4wF696c1qs8IAHQCh4HVRR5btcdz1wBHgFcBOp/V+rFqVnj2/rlXYyb4yT5q/r4QkW8eN1PGiUiD1Tu16jUl5JpeEVljjAnd1I1U4gJNdnt8bmzpxdAlIjuMMfdrdYxU4RljHonIKhE5JSL9XiRmQ7/V2BQleEmyyGGPpG4Tkc0i0mT33osqlX+LSKeIPBKR2yJy0xjzIY4BL6s8wGQ7/WysmodP8lhCD4jIV/u+x07TPxpjdMVaUlJSEos/7JO6tUXD6MEAAAAASUVORK5CYII='
    'rendimiento' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAGEklEQVR4nO2aa4hVVRTH/9spc3yblm/UEqmMijIzRLLHh4QkcRAhlMyEJKg+9NGCHqTfSpMoKNOMjCYtEy2hSQwfRVpaKpZmAzapqODkW0fn15c1ddruc++55557j9H84X7YZ+291vqv/bh7r72ldrTjfw2XtwPlAugjaZSkwZL6Suojqauk7l7VM5LqnXNrcnI1GwBXAZOApcBeSsfkvDmkAnArsAg4loJ0FEuieq/Ij1IyAKMlzZE0MaMp2ylauGwDAPSS9KqkR4sQb5G0XdIOSYckHZV0UlKzycdKeiZSvzXa+LIMgM3TtyVdHVPloKR6ScslbXXOnS2gq6P3qTWmav4AHDC3wPz9BagDakrQOd3TsbSyLFIC6AwsT7CInQLeB25IqPcxr/3iqLxDxRiVAKCHpAZJdQmqd5Y0TdJOYLGtFYXgy5ujhdwDYOTXSrrbE52VtE/ShZimNZJmSPoOuLmAiWu88uFoIdcAWO81SBrjiX6UNMI5N1xSD0njJM2T1BhQM1zSZsDX0QY/AEczcr88AL2BHwJzfCPgb2Pb2jjgYeCnQLtjwG2BNlu8ehOqQrAQgJ4BxwA2AN0StH8EuBhovz/aHqgFzkfkrXZ2yA/W89sCzq8DuiRoPxVoCbRvwxuRuvd4sj0VJ1jE+TjyDUDnBO1D5P2RcBG4w+q/7smWFLNRMRQY9l8n7Pm6APkWYBqwy/u+GKgBDnnfJ/p6Ux8ugOsk3S7pevuv7Wbn8FpJJ+zvq9m2nuclzZI0wFPzlaSJzrkzCew1SRoY+XRB0jTn3EfAg5K+iMhOS3pc0oeRb8ck9XfOnUvLWUA/4CXg50BPlooGoLYE201ez0+NyDoAv3r693nlReUQ7wi8AJzOgDjAl6WQNx8eAv6w3yU7RuD5AvZagVvSkr8W2JwRcZLO+RR+ji9g89O4dgXXAGCkpNWShgbEZyVttrP4YUnHJZ2y3NsASc9ani6KHZLuSjLnS4UFtTlwxEfSnc6570tVOBI4HIjmAWB2gd1a3F9dycO+VATmPcA7aRSNAA4GlK0BehZo1zNH8oOBM57dowlOi5coGgb8HiCxsFgiApiXE/nuwPaA7dIywMAAoDGgaH7C9m/mQL6rHaB8zE2j7LWAotPATKBTgvbDgd+s3SdVIN/F/lV8fAyUvskDFgSUteGI5esGFdFRU2idyAqWQlsX8HNj6sDbFAjt16NoAeqBcZmzSu5nre0kfXwb9+9UinIH3A+sjDlzR7Gi2ufrAuS3ZDrybCh/ViQAAJ+nmm/pfKq1hdXHNqB31sYWBgydiwnC6EyNh/2J6/nsyZvBk56hRmCoTQ8/lzc7cwf+7Uv1ej5idJNHfkhE9p7nyBMVcSIv8ma4PzDffgM92W7PmbEV8qEW2FF18kWc6mfn6zacT5LPS2EnruebciOvf3JzUWyugI048gAvZ2krzc3QSK/8TUa+SEZe0ipJD8RVydJemgD49+s3Aldm4UwC8rKka2ZIE4CdXnmCpA+ALB5bLAuQb/LKFT1gFYVtlTcF5mZ9OUEAesWs9k9739JndwMoeQQ457B7/L2eaIqkZWUE4U/v9ne7jQb/NrfosbwqAAbFvNNbnnZNsHzCW5ZZ6mHfZnj6382cTFpUIggBG095uhdkobcNZT2QcM41SbrXXnJEUWcL499BsNTVOGCWkRqT8BTpX5efKMdnH2Wv3M65JmC8pPV2T9iGKZK6Abvt+cuogL21wHTnXKFXG3298vFyfa4IbDr493NJsKKI3vVe/UnVY1UiLAh7UgQhmF6zdPdZr+6QUN3LBnZYCqWpW+0efwmw1ZPVx+h60qu3q/qMUsA2SxOBOcBzwGSgb0R+n0esxc822xWb/8DhxVwIZQ1gSCC99kpEXgOs9uSnokH8z8LIh26fjgCdbPT4N0wAc/L2vWwAA2PIt2FmTDJ2Q1Ybq1xh6bVC8G93sStv/7VnZsj7rfAqSRcjZf+gc8QeUR2psl+VgSVaN1nKfaEtditjRsMB4Ka8fa447J7Bx35gRN6+VQW26kcvZBuBYXn7VVXYrfQCe5/gP6ZsRzvaUTn8BcNIad3PrDN6AAAAAElFTkSuQmCC'
    'juegos' = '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'
    'limpieza' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAFE0lEQVR4nO2bXYgXVRiHf6eydLF217XSbanIqIyINaIyDLLEi9YuKygQkigsCCr7vBDEy4ikCy+M6laQujCJdJFuYqsLlQzNdf0KMzLWj02lXF2fLvao07szs/+ZOWf+S+0Dy/LOnnnP77wz553ztdIkk/yvcc0WIElAq6RFku6XdKOkqZKOS+qX1Oec29ZsjVEA7gXWA2fJZwB4FZjabM1BAKYAq4Bz4zTccgB4rNn6KwF0AdsLNjzJCPBOKD215gCgU9I3ku5I+fMeSZsk7Zb0t6TZkuZL6pE0LaX8aufcyhpkhwHoAH5OeaK/AE8CqQ8DmAmsAc6n3Lus/paUBNiQ0oAN/gvQyP0LgUFz/zCwML76igBLUxr/OXBVQT/3AaeMnwHgmnjqKwK0AyeM6D5gSkl/S1K6w7vhlQcCWGnEngZur+hzTYrPznCqAwFMT+m3bwbw2wYcNX4n3hcBWG5EDgLTA/l+2fg+CFwRwncwgN5YTwm41r/6SRaH8l8Zn/yGjcDbAtfxifG/LqT/SgDPGnE/Rqhjkanjp6I+YvaZecbeFKGO7yWNJOy7Gx1YXaTUXACYI+keSV2S2hI/ycofkTQrYX8n6YCkQ5I+c87tL1N3ipYdkroTlxY753pD+LYVdQLvA4eozkiowQuwzvheXuT+hroA8IKkfZJWSLqltNp/17sauCGAr6PG7gjg8zLA2wGeeDMYAnb5h5dJbg7wM62tKeXO+AQ04NfuTkoaknTClLvT/+73vz8yeaEuXnHOrS18V8rKzRDwYtnZF7C3SW9DfwPyxoidZ5yMAAvKNDzhc2OTAvBXlqa8JGiHlV86576tEgC/1JXkaRcBSe2mnrNZgvIC0G3sr4u3t2nMMPZQVsG8AMw29p5qmmrFfgqPZRXMC8D1xh6spqlWbAAytecFoOEoTkBmGrvUG3CdsTP70QSk4YeXtyp7pbHPV9OUynwggls9ZOxSAbBvx4VqmqSUvPKa/4lNqS4QIwC3BvBRhswkmPcG2PH/+gCva1tVByUp1QVsAJ4Kp+cS2yUFWRgxPG4GQ6UCUAebnXPvhXYKHDYBKDUOqINdkfwG+QxeMAF6RlLVJLBC0gMJO3OWVhZgmjlPMCzpdFb5IgH4wjlXaSwAPGcujWQUrcKYUaBzLvPB5XWBYWOH2IK+2tjnAvi0FBrC5wXguLHtHLsMdpoaY35h34DcSVxeAOyNN5fXdIkuY9sghyDYG7DD2D3lNY2e7pB0U+LSSUkHq/jMoFAA8pLgFknPJ+y3gBZ/fe/FleCsxOi3qFr9wsrDkl43RbZWTaoZFOoCmfjt598jLlQ+EaS5Y3Xb0yNv5JXP7ALOuVOSlkWaBn/snPsqgl+FzAHyInsk/RpE2ujq7CpJhfbvChIsB0ijQdjiDzUtkbTAn+juTOwIj/cpPSxpp6Q+SRudc7813JRy2P3GPyLXdxngQ9P/bOKrQ4PdvZ6TVz70ZMh+1+3Apw7sqlPuGxA6ALa/WTFR8dvtLYlLf/pknknoANhkeVdg/+NhD2DuG++G0AGwB6EeBELMIRrlUWMX3xWuCrDbJKG1WUfhA9fbAew3dS8d777gwnzm/8Bc3impV9IRf4jiTKDq2v3PXD9eSQ6DhyXNcs7ZQxtxAVr8EfZmYx9CrUGYG3keMR6bm/4/BMAM4NOMf3WJxTHgpSI5p47k1OoPTXb7cXq7+VZXYcgPvo5I+kHStkhT7Ekm+a/yDx3R91CNQCDWAAAAAElFTkSuQmCC'
    'windows' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAADcElEQVR4nO1bz0/UQBh9Y5AlepAf6km8eCBehIvLzYW96p8oVzCyevOKJxE9iSYqCRyEm8ZlIdEENDwPfGD3ozPtdtpuS/uSZvfbnb6+eZ2ZTqdfgRo1atSoUV2YpDuSHAMwD2AWwAyA2wAmAEzK5w0p2gBwLeFhfgM4ku8HAPYBdOXzO4AtAJsANowxRxFc6YDkPMlnJA9ZHBySXCHZzLLiUyRfDrumETgh2SE5GbdesboAyRkArwDc83IxP+wAeGyM2YoqGGmAuPneUvldAGsAPsn3/cDWkzLHxphfIbzsE2LMBS0krwMYlXBcxpaz7S6ABwDaAKZDtO0AaBpjulF1dILki5Cmtk6yRdJnEO2DB48huSCaNFaT8p6Rz0u/CuIpyREv4hQNCPCNkFwKGROSD4wysgbxJo3KIwMD8N+Et4p6JSnZWMilrpWGUGRkgPAuKuoDko0kRC1F9M2nz4fwZ2WAIbmr6B/Zyl9xcM2q+LUxJjWhWUE0rqmf52zlXQbcV/Gmn7RcobXqupzDZcBNFe/6acoVeyqeshV0GaCnk/t+mnKF1mqdGlfFgAlbQZcBeqcyG5CoBYyruGcpV0Rorbou53AZcFXFx36acsUfFVtnry4D9H8nfppyhdZqrWdtgINE/1f4WWAAqRig5/2VbwGVM6CvBZThRugMxpjYBlhvb9O8RS0CwtYcEdECKoHagGELGDZiL3Da+lBS6DEma34bXC2gjyDN9cCsQTL2JdxlQOxLSQGRigG6CVXOAL1TabpAVgZUvgVUzgC9qjL446XhYVTFf20FXQbohUXruloBoRd0rTkCLgP0Ttal5QJCnyzrivYgLaBMBsRe0r+sLSCVLvBTxWF5OEWF1prIgC8q1o/Liwyt9bOtoMuADypul+GGSDS21c+DP9on2ZD0kiAWUhRa7BQZhCdJrZcgSWpDUS/7EDZD0uSWSpYm99CXuKPFSiraQoESJRdDzjxJPo/a3zdVdk8Skj5KCk1PpcueHsSYCxMRXWlLqmzwej6htmkZ7dsA7oRo25ZUWWdew2VNlt4G8CROsnSsW1whagLoFPwhKQGsypmPrHyyI5wOjMshl8hh4kA0DTzg+QxiDXllZk5embkVeF1mMvDKjPG4le4FWlxwfOkC+AHgq0xy3uX2ykyNGjVq1LhE+AcmjN6x6n2/zwAAAABJRU5ErkJggg=='
    'apps' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAD+ElEQVR4nO2bTYwURRiG33JxEX9g1kCCYkKMARONEIwHfoxBPREPkigmHriRcF0S9UCIEk7ABW6GE4kHDsCBn6BnDoAnf0hM9LJg/FlNjJuwsOvuMvN4qU16v67Znu6unp5l+0kms9Vb/fb3vVPVXV1dLTU0NCxnXAwRYFjSZklPSGr5zSslPZmx68v++5eMev9JmvZ/35M0K2nMOXevZOjFAUaAUeB7YI56GANOAC/1O/k9wN81JR1iDvgMiNKis5I/AHTqzrgLX+U1IVdlYI+kK5JWmH91JN2R9I+kSb8t2W9D7DPlC4vUTZ5PnpK0WtImScOBusecc1/0kE4+gLXAX8bxGeAIMFJAbwEF9h8GPgbGjVQb2JVXr5cDnjMHmgPeK6FXyoCEzsaACT/5K1McgL2B/na4pGYUA7zWW4Hz0udlNJPiLeB3I/4d8HhJ3WgGeL0zRnIGeKWsroCzAeEtEXRjG9AC/jSy10tdGoHdgaYV5Qwb2wCvuc/qAvuLiq0EfjZit8s2/YR+dAO87lUjPQ6sKSJ01AhFvbxUaMBG4IGRP5VXZDMwbUS+jBWkKjRA4R/vIbA1VDd4ggB+k/RCzKAGgD+cc6mcHrMbgIOPYPKStMHntoCUAZLW9SeeWkjlFjIga3JiKZPKzd7VhbjgnPuomniqBTgfuOtcQKgFLCsaA+oOoG76YgBwCpgKjNO7MZV79FaQyg0AdkoalbQqx26rJI36fSul6QJVH8A5d1PS6YwJUsu0pNN+30rpZRxQGufcIUmH+nGsvDRdoO4A6qYxoO4A6qYxILDNTk9V/8S1Omzsqam3R90Am18nq0Ko0lLuJo0BptwYkFVBgXPAsjPgoSkPxY2pr9jY27ZCyIBJU87/XG1waJlyalldyIB/TTn38pcBwsZucwsaMJEhspSwsdvc0vjFR0lmKguvYvxijiSpR/upFuCcm5X0ILFpuNDz9ZoBWmYZ3X3n3Jyt1+0Sd8eUX40bXl94zZTHQpW6GfCjKe+IE1Nf2W7Kt0OVuhlgJyM/iBNTX7Ex3+h5T2BDYHHU7ughVgTwrom9DTyXV+QbI3IXWF9Z1JEA1gO/mtivFRF6I9AK7gJvVxJ5BIB3Asl3gG1FBU92eXZ3C/gEeLPOSySwxsfwKfBtl1iPL6ax6GwPMCTpoqS9GbHM+lHW/Gd+HNEOjb9zsjpxU/O0H9+P+E/WguhLkj50zqVugnoGGPKvpQzqSxIhOsBx/wPGAXgd+NqfUQeVNnAtT5/PPeEJPC/pfUk7JW2V9KJvmnVw349af/Bjl8vOufE8AjFfmxuR9Kz/nn+9ZYWkZ0rKTyYmaab8Le2EpAl/39LQ0NBQmP8BVrsgeyhSHl0AAAAASUVORK5CYII='
    'internet' = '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'
    'seguridad' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAEmElEQVR4nO2bTWgdVRTH/zetMa1N+iHR2rqQ2g9txQ9ExNpNBRfRaFwJVfshWj+WilpdKCIIUlBRRBDFRdwKCqIBq3ZhVVzYlVWaFIlNaE2rYD7aJjHJz821pMe5815m7syk9P1gFue9e8/5n/Nm3ty5947UoMEFjSs6ALBQ0lpJ10laKalV0lJ/tPpmo5KG/TEq6bikQ5KOOOemitQXvQDAGkkdkrZIutYfzRndTUr61R8HJPU4536LqTd3AYAmSVsldUq6S9L6ONKCHJbUI+kzSfudcxQcLxmgDXgMOER19AF7gBVZ85jzGQBcJek5SdslLamz26CkXyT1SRox17vM/0KbpHWSNkq6sk7/Y5I+krTXOdc/15zqAlgBvAtM1vhVxoEvgaeAzcCyHDGXAbcDTwP7vO80JoB3gOWxk78DOFEj6W6gC7gkavBzdSzxMbprFOMPYGusoPf5yiZxFHgBaI8SbG662n3soylnQ1feIOuA4QTnvcB2YEG0jLJrXOC19CXoHAbW5nH+hXE4BbwIZL2vFwbQ7LVNGc2fZ3V4EzBjnD0aXXlkgN1G8wxwQxZHrxpHXxWiuACAr432V0Jtm1L83Grs9+NJLJwPjH1bqGFaAa429sF8mkrlJ2PbXM6SVgA7vDyRT1OpnDR2cGCUVoDFxj6VT1OpjBk7OGRPK4C9x0/n01QqM8YOPvOkFeCcTpU9dmbAOWd/rOCALa0AFwSNAlQtoGoaBahaQNU0ClC1gKppFKBqAVWTVoDJ2cZ8nAUKAVxsPpoItU0rwKix610DmA+0GXsk1DCtALZT3Ln2YrFrEfbHPEtaAY4Ze00+TaViJ0AGQw3TCnDY2Nfk01QqG4zdG2o4lwLckk9TqVitNpfaAFvMzOpANHkFAwwa7cFJ0TQnzcCYcXR9IYoj4tczZjMCXBRqH7wEnHOTkvabjx+KqrYYHjT2N865fzJ5AraZah5LGGTMG4AW4LjRfH8eh4sTFkd3R1UdEeAJo/VvYFFep68bp0fm41kALAL6jda9MRyvTtgf8HwU1REBXjIax4FVsZy/bZyPAsHlprIB1gOnjMY3YgZYnrBF5nu/CbJSgIXAj0bbUJ69SaFAu/g/b0YNkk2XPTsBdhQV7JOEYJXdFfw+RcvHRQZsB343AaeBnYUFDWt52MeeTT9wadGBb0wYIpdaBH852uRPAzeXJeCehFvjNPB4CbGfTEh+HLi76NhWSEdgs+J7Rcwf+n/7txLiTQD3xo5Xr6iuwCbKb4GVEeNcAXyXEGcc6IwVJ6u4Tj8wspwEtkXw/wDwZ4L/EaAjThY5ATYFdmoCfJplSAqs8n2T6AU2FpNNRvz7AyHBY8BrQM2pdf9QsyewRRegJ/pu8Fj4fbvP+ltSEgP+kbUloW+L/24g0Pc08Ix/QyUahbw0BWyQ9KGkzYEmQ5K6Jf3sNWyStEPS5YH2ByQ94pwLzu7OO4Amf89Oe8+gFkP+rDh/1zCBpf76PzOHxM/4PnaJ6/wFuAx4GfgrJfFhP9hZXZauwl+ctACtku70m7H/GywNSfpB0j7nnN3l2aBBg+L4F6W7cDNvn9M3AAAAAElFTkSuQmCC'
    'productividad' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAFP0lEQVR4nO2bXW9VRRSG37ElasDSmGiEGimFBK8UGxIxypcBxRpjvFBiREVvjF/wEzTRH2D8AUpMKyAitEVvJIAgREIsRW+oFPED9MLEgm0hBunjzZScLmaffXbPzKaEvkkv5nTPWu9aez7WXrNGmsY0bmi4shQB8yUt8n9zJTVLmuX/PSLpnKQ/JA1IGnDOnS6DVzIHAM2SnpG0WtIqSXMKivhT0j5JeyR94Zw7n4hqXACrgK3AReLhope58lrblwmgAzgc0egsHALWxuJd9xQAFkj6UFJHzqPDkvr8HD8t6W8/9+XXgtsltfk14gFJt+XI2y1pY1lrRRDA28CFKm/rJPAOsBRoLCC3EXgIeBcYrCL/AvBmWivDBGcDOzJIjQE9wDIgxghzwHKg18sOYTvQFMe6fEJzgR8yiOwF7kuoezGwP0P3caDoTlOYwELgdED5EPBCjDdeAwcHvAicC/D42a9JSRS3ZBh/BGhNorQ6nzbgaIYT4o4EoBn4MaBsB3BzVGXFeN0K7Arw6o+2JvghF1rwPgIaoiipj18DsDnAb1ssBRsz3vw1N34c3gmhkfB6vYIXBELaI8At0dhHgp8Odk0YrWt9AnYbgUP+q25Kwr8wuzvsmqywjsCQWh+ddWQALwd4PzYZQd8aIQdi7vPAHOAD/xdt2/KL9j7D/XBRISuNgDHg/lgkvY5DFfIPRZbdHgiblxcRsM107o5J0Ou4XCH/cgL5XxobPq21Y3Ng5V+WgOAEJJC/wqi4UFNwBLxiOp5MEeOX4ADnw+JKvGSfuynQd7VpdzrnohNMDc+5y/xsbbsawFnjtQdTEEw9AryOR4yas3kd5psO/xTJ5BQkV4YDZgDDRtU9lc/YKXCvaR9zzv2XglwZcM5dktRvfp5go3XAItM+kYZaqRgw7Qk2Wge0mPapNJxKxaBp313ZsA6wqejr4zSmOqwNE2y0Dphl2iMqCcC6RKKHTbuqA8qE3ZI6EzohE9YB9o3bERETmyRV7jCNiZxgp/WEEWEdYIfL7MhkrsA5t0PS8wEndEXOO1gbqjrgjGmnybF7OOc+l7TeOKFB0sfAs5HULDTt3zOfBNaaqOmbSCSqAlgHXDK6/41x3gAcNHKzs0NAa1mhcEB3yAlP1CkzNxQOdbIfQ0vrIVGQ8HP+zQMMADPrlJf7MRTaBvebdrRihDw45z7zsfqTktqdc6N1irTc9+T2ADYYrw2WcegZGxkJkfzdxZ/926KH2hOKUwSBxO4okFd1cqXzVtO5NznjyAC+MjZ0FukcSosvTso4IoAlXI1iid3AwcjB62Et8HPfVpEUP3cIBEWEsqpTDYGsNsCayQrrNYKGgLborCPBl/DYw9Gd9QhsC+wIR6fw8Xif4ToCzKtX8FuBIdVTVohcC3yBRKiK5bVYCrYHhG+eClUivqjykwC/LTGVNPk6PIud13I6+GHfE+DVV3PQU0DZncBPAWXfA/abOzn8l+t3AT6ngLtSKV0QiK/xK++GEgslXwXOZxifdpfylR39AeX4KpL2hLqXBAK0ymGf5s0HiDQFiijGMeaLq1ZELJZeGYjtK7El+pyvkdwb/isrC6eA94CHgRkF5M7wyYz3M8pzxzFa71YX4w21+gsTT+U8OiLpmD+r+0XSX/43J2mmpDskjV+sWlxDSr5b0ibn3K/12hAFwOOBBGQKHJh0bF8G/OWGrpybJEUx6mVGr1VKeW2uSdLTktZIejRw8pyHM5L2SvpaUrdzzh7aREGZFyfnVVycbMm4OHnWrxEnnHO/lcVtGtO4gfE/SvJt0Lv/iHQAAAAASUVORK5CYII='
    'bienestar' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAE8ElEQVR4nO2aW4hVVRzGvzUzWT2Eotk4ORikSGXmVGTlLWNC0+olRCgosQtRUBRdDIoikBKCgki6gEUhRlG9NGnGOPXQQLdRKomyKBhvM6OjDtnM5MycXy8rOPNv7TP77LP3HsXzPZ112P/v+/5rr7322mv9pSqqqKKKKqo4beGSBgKTJN0gaYakRkn1koYlHZO0R9IuSd8654YrMQjUSbpa0uWSZkuaJKlGUo+kvZI6JbU65/oq0YlrphZYA2wHTjA2+oBNwPwEWvN9bF8MnX+Az4A7gdqskl8O/BTDTBS2AvNi6DQB2yrQ+RFYlmbidcAbFRgqxhCwHpgQ0DkTeN5fkwY2xhkNJecA4BxJ70taEXHJD5La/LPYLalWUoOkS/380BAR1yHpVudcp9e5QNLHkq6IuP6gpFZJu/3vET/nNEpqlhQ1slok3eacO14qz6jka/xzZTEMvA5cGCP+RqAt4g51A4uAJUBPxDVtnqNmDK2ZwJvem8XWseKjSJ8LkP0GzE3AdROwN8DXDwwE/u8EVibQmQf8HuB7tlyiRcCIIfkaOLdcU0WcE4GPIu50MT4EJlagMxX4xnCOAAvKIfnSEOwDzktqqojXAc8AhUDiBeBpIPHapEinHthv+HfEDb4+YGxxpaaMxr3meR0G7klZY2mgk6+LE/iBCfokTWNFOqv8XdoPrMpI41OTy3tjBdQBR0zQtVmYywPAQpNLb8m1AbDYBBxM45kcL/g5p6vUDbXvxybT3u6cI3ur2cB7/9z8PWqxZTtgmmnvycZarrA51Bc3bAfUm3Z3Np5yhc1h1E22HXCWaQ9m4ylXDJj22cUN2wG9pj0lG0+5YqppHy5u2A44ZNqzsvGUK2aa9qgcbQfsMu1rsvGUK+w6ZmfklcAUs04fBuzEeMoAaDBL7gIwufiaUSPAOddreqhW0urcHKeP1T6H/9DhnDtSMgJ4zKycfk60oTDO8KvA3SaXR+IENgb25W7OxXWKAG4xOZwAzo8bvNkEf38qjQK/Hddhcni3HILLApsWazN1nSKAu433QtlbecAWQ9JVyZZYXvBbYnaTdXMSokbgb0O0JRPXKSKwodMPzEhK9hT/xx2pu04J/tjO4slKCOuA7wzhAHBlqs5TgN8StyN2J3BGpcRzA8R/ACfNh5Jfwf5pPB4H5qQlcHtgaLVmdhJbnreaiMPUNWkLvRIQeTVVkWS+NgZ8vZyFUF3gwARgfepi8T29EPDTHjp9TktwWsQZ3xOZCJb2si7gozPzr1fgEuCQES4A92UqPNrD/YGVag9wcV4GmoCjgU54OAftBwIHt325v5qBBf5VY7EhQ83QsO8HlmSlOZahlcBgwNSLaZ4o+W/7lwI6g8DytHSSmlsWMRLeSmM2BiYA7wT4/wKa08miQgBXAYcDJr8C7LZ0ObyTgS8CvEfLKnjIA8CcQFECvmTlogR8s4BfAnxdccrtxgXAbF9HZNFbzrMKrAgc0wP8CpzcZxUlhm0B2FBqa81PdusCr7mKH6dc4SeutwNJALSE6o18XU9LRMymzJa3WQJ4PKJ27xjwGrAWuMvXHYZqgoeAR8c7j4rgi666I+5sKXQBS8fbfyoApvuvtLhoB6aPt+9U4UvtHwIOlEj8APBgnhstuRdA+T26ZkkLfbGzJO2T1C5ph3NuKG9PVVRRRRVVVHGa4l8AszDIoxYqFgAAAABJRU5ErkJggg=='
    'apariencia' = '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'
    'defecto' = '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'
    'escudo' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAEmElEQVR4nO2bTWgdVRTH/zetMa1N+iHR2rqQ2g9txQ9ExNpNBRfRaFwJVfshWj+WilpdKCIIUlBRRBDFRdwKCqIBq3ZhVVzYlVWaFIlNaE2rYD7aJjHJz821pMe5815m7syk9P1gFue9e8/5n/Nm3ty5947UoMEFjSs6ALBQ0lpJ10laKalV0lJ/tPpmo5KG/TEq6bikQ5KOOOemitQXvQDAGkkdkrZIutYfzRndTUr61R8HJPU4536LqTd3AYAmSVsldUq6S9L6ONKCHJbUI+kzSfudcxQcLxmgDXgMOER19AF7gBVZ85jzGQBcJek5SdslLamz26CkXyT1SRox17vM/0KbpHWSNkq6sk7/Y5I+krTXOdc/15zqAlgBvAtM1vhVxoEvgaeAzcCyHDGXAbcDTwP7vO80JoB3gOWxk78DOFEj6W6gC7gkavBzdSzxMbprFOMPYGusoPf5yiZxFHgBaI8SbG662n3soylnQ1feIOuA4QTnvcB2YEG0jLJrXOC19CXoHAbW5nH+hXE4BbwIZL2vFwbQ7LVNGc2fZ3V4EzBjnD0aXXlkgN1G8wxwQxZHrxpHXxWiuACAr432V0Jtm1L83Grs9+NJLJwPjH1bqGFaAa429sF8mkrlJ2PbXM6SVgA7vDyRT1OpnDR2cGCUVoDFxj6VT1OpjBk7OGRPK4C9x0/n01QqM8YOPvOkFeCcTpU9dmbAOWd/rOCALa0AFwSNAlQtoGoaBahaQNU0ClC1gKppFKBqAVWTVoDJ2cZ8nAUKAVxsPpoItU0rwKix610DmA+0GXsk1DCtALZT3Ln2YrFrEfbHPEtaAY4Ze00+TaViJ0AGQw3TCnDY2Nfk01QqG4zdG2o4lwLckk9TqVitNpfaAFvMzOpANHkFAwwa7cFJ0TQnzcCYcXR9IYoj4tczZjMCXBRqH7wEnHOTkvabjx+KqrYYHjT2N865fzJ5AraZah5LGGTMG4AW4LjRfH8eh4sTFkd3R1UdEeAJo/VvYFFep68bp0fm41kALAL6jda9MRyvTtgf8HwU1REBXjIax4FVsZy/bZyPAsHlprIB1gOnjMY3YgZYnrBF5nu/CbJSgIXAj0bbUJ69SaFAu/g/b0YNkk2XPTsBdhQV7JOEYJXdFfw+RcvHRQZsB343AaeBnYUFDWt52MeeTT9wadGBb0wYIpdaBH852uRPAzeXJeCehFvjNPB4CbGfTEh+HLi76NhWSEdgs+J7Rcwf+n/7txLiTQD3xo5Xr6iuwCbKb4GVEeNcAXyXEGcc6IwVJ6u4Tj8wspwEtkXw/wDwZ4L/EaAjThY5ATYFdmoCfJplSAqs8n2T6AU2FpNNRvz7AyHBY8BrQM2pdf9QsyewRRegJ/pu8Fj4fbvP+ltSEgP+kbUloW+L/24g0Pc08Ix/QyUahbw0BWyQ9KGkzYEmQ5K6Jf3sNWyStEPS5YH2ByQ94pwLzu7OO4Amf89Oe8+gFkP+rDh/1zCBpf76PzOHxM/4PnaJ6/wFuAx4GfgrJfFhP9hZXZauwl+ctACtku70m7H/GywNSfpB0j7nnN3l2aBBg+L4F6W7cDNvn9M3AAAAAElFTkSuQmCC'
    'ubicacion' = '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'
    'ia' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAFCklEQVR4nO2bS2yVRRiG30HuqSGRSIGCURJLowhqEEXjjYTExJiYIDWI1UBRVsaFLnVH4tYFCxYajIrgyoXFSIzKwsrCRUkreMEIUcEblRRraUt7Hjef4Tidc84/f/9LE86bNOn8Z77vfWfOXL755j9SE000UQaAZcDr9resbD2FA+jlCnrL0uHKIgYmJc2yYsU5d00ZOmYlqFMEd2k6yuyAGYHZWTkCVkpaJWmxpOjhDGxNUG1S0qCkH51zP6dTmiGA5cBrwHmKx3njLmcHAR4DLpTQcB8XgEeLbnwXUCm75VWYBJ5K05bobRBYJ+mYpAXeR4OSBiT9mdDVfEkd9v+3kkYT2i2RdJuk67znI5I2Ouf6E/pJB+Cw1/ujwAvAvFyJ/69hHvCicVejJ2/i1YGhn2T1zktPp6elAqzOk7DbI/wsN7Lkmj73NHXH2McGQrd45Y8j7fPAEa/cUaNeELEdcL1X/jXSPg+c9cpLYoxjO8CPHC9H2ueBSa8cFYXGhsK+80qtisDDkh634gfOuaMxRBH2E155TgxPFID3vQWns0a9l73dogK8FMGT2B540tN0cDptbCTsgEe2LVCnFRhjKsaA1gQc9ez9NUjAdq/euzFtil0Dksy32yXNDTyfK2ldAo569ncEnvsa/ClRF7Ed4DsPrSH1jqm/JOCoZx/6zNeQaweMe2X/PCDn3ElJhwO2PfZZXdSx/9A5903g+XyvHLUzxXaAf9CpdRbfJmmvpHO2T++VFHNaC9lvr1HX1/BHBE8cgB3eglN6JAgc8TQ9mydZu0d2GWjLjbCxnpWmoRrteZMe9wjfyJWwvpb9npa+Ikh3eaQVYEvuxFN1+EdhgB1FEM8GTnjEl4Ancie/oqEzkAwZAIq5XAHuAsYDI+FNYEWOvCsCwx6LEu9M4zP11RjwjKS3Aj4mJH0q6StJv9m+PCrpUiTFAtvj50haKmmDpE2BwAdJXc65A2nbkhqWHfZHQpEYA2rFB4V1wvrAmlAEBtIO+8xhC2M30FdAw/ssIMvkWi/z63ELRO6VdJOlp2bZPG6JdDVs60fFwtvTkr50zn2fteYmmriKMZ04YKGktZJaa2RwisC4pN8l9TvnRgphBDqAQ8BIASt+UvwDHMz1Wswav7vkwKcRxoDn8mr8zrJbF4HdSduVaA0AOiT1By4dTkk6GcgVFoW5dl95s/d8XNJa59x3mbDYnK/G30UefxsB2GqaqvFeVs4X2iJTjcITII0QSJAMA1Oy1mkc3+M5nrGhKPCDp3VDI5skaXH/ujmUm58pOOGVlzYySNIBfiJjcZymQuHfHU4/OLLX2qsxAayftuOMYWm6ySqdFaDhCEjq/JjXCYPA3Zk4zwDARtNUjexewQceCbwdNgzsyowkvbbnA7tUBdicNdEewugBbs2ULJmeNcBHNTTtyYv01RqEE3YY2QTk9iMMwBnHIW++V+OVvPj/E9EFXKxBDnAG2AdsyeLeEGgzX/vMdy0MAU/H+k/1bQGrJO2X9ECC6n9J+lrST5bbO2v5voqkIauzyLbkFkltFnvcIGlN4J3gEI5K2umcO52mPalhr8z31/lW8sbxwl+VD3SCAx4C3ikoSTICvA08mMV6k+mCZYeP+yVtlnSfDeFrp+n2ok2hXkmfSPrCORd7zVYTuf5szr6hGyW1W+5wuYWrLTbnF1nVIVsThu01nHN2r3hK0hnnHHnqbKKJqxj/ArdnBq5yTBgjAAAAAElFTkSuQmCC'
    'candado' = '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'
    'ojo' = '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'
    'busqueda' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAEdUlEQVR4nO2aT2hdRRTGv6mlTahJE93YbqRiEyqRdqG4qg3pQii6iAlkUyTgQitidtFFF7oQFHRRcOOyYvBPV24EsdBFoYUQrf+oVNtEodFVbWxMaEjyfi4c8HE6d3zz3p2bJ30/eIuB9873nfPmzp0750odOnTo0OHuxeUKDOyQ9ISkYUlDkgYl7ZG0y3+WJK1IWpB0RdKcpHPOuSu5PGUHcMBR4DSwTHNcA94AHtrqfBrGJz4OXGoy6RAbwAxwYKvziwIMAl+WmLhlHTgF9Obw3/QaADhJU5LelrSj4GuLks5KOi/psqRrklaccytAv6Tdfm046NeKYUndBbHmJU045+aa9VwaQBdwJjJ1PwFGgG2JcXuB54FvC2LfBibzZda4yXMFBj8DBkrQcMAoMB/QqAHT5WSTbqyrIPk/gGcz6HX7678W0HylbL3/MuOATwNGvgcezKw9Bqwa3U1gLKeuNTEVSP6iX8yq0D8M3DL6fwIPVyE+BKwZ8e+qSr7Ox1G/ENYzC9yTU9QFrvubwL5sonE/LwZm4omcguMBwdIXvERP9hZ8A+jJJTZnxD7PIpTm6QFgyfh6LYfQiBHZKOM+XwbASePtd2B72SKnjcjHpQq0ANAXmAXHyhTYGXikHSlNoASA942/D8oM/qQJfj11b5+bgMfF1BixhI6Y8VnnXC3dZlYuSlquG+9NXaNiBRgy4/Np3vLjnFv3RajH+o4SK8CgGf+YErhCrC/rO0qsAHvMeD4lcIVYX9Z3lFgB7jXjWymBK8T6StoRxgqw04zXUgJXyG0z7kr5cawAK2a8KyVwhdh/fLnge0FiBbBT6/6UwBVynxknXaqxAvxixvtTAleIXfUXUn4cK4BtUR1KCVwhB834p5QfxwrwlRkPpwSuAqDPFKAm6VJZwQfNPns1V3emWYDjxmNy8oUzwHdp6zcZ3ZLGm3abh+fMuNzDGuB1U+Ef2uWJEHjEH43Xk/Qc0IjIPn8KVM9oqSJNEuhRXMglNGOEfgW2dFPkzwFst+jpXGIHfIu6nlNZxBrz0wv8bPzM+m51NtF3jGANqHxB9D0KeyS+CTyeW7jHv7pSzypwOKvwnT7e5U6qmY3AY4G21DLwVAXaDngrkPw3QNLTX6tGJgOLzxrwQkbN3sjLGC/n0o0Zmi4wcwbYW7LWCHC1QA+/OE+UqdmosanAJgTfrj4J7G4x/lDkX2+bIoz5hEMs+abFkUbbVUC/39t/UfBGCL5PeSJwW94AjjeTR0v3TmC/pBlJsdvQX/7o+rKkq368IqlfUp9/nj/kP0Xb7Jqk9yRNO+fW/C34I0n1xd2UNOmc+7CVnJIBtgEv+RZ1DmZD93nfti9tJpRRiB7gVd+lLYMLwDOxHV7bFcGb2g4c853l3xIS3vSv2r6Z8npsq0XIt3/+1+CApEclDfimRY8/Yb7pT3AX/DHW1865G01qtM+asFW05eVQNcBEoAjr7XKGUQkFRbi+1b4qJVCEu6sA+qcIo8Ci/+Q5LerQoUOHDv9z/gY393zkRVxBxQAAAABJRU5ErkJggg=='
    'archivo' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAE60lEQVR4nO1bW2sdVRT+VmqSai9JxWKttjEVRGi9UC0Vb/gmKJUigiK09cUHX7T6UvwFEgUFH3xQXyJY0YdK6gWKD0bE0lqJ2IqoLQZLjYra0zYkRxOSz4es0unKnpk9mTXnHNPzwXDOnL33+r61zr7MnlkDtNHGJQ3xMkRyCYAbAfQDuBLAqsTn5VqtN4KTAM7o9zqAGoDTic9RAD+JyIyH7lIBILkGwGMAtgPYmnC0atQBHAbwAYD3ROSPBvHOgeQKkgMkJ9h8TJB8keTyRjm/geSxZnsdwFGSG4r6U2gIkFwL4AiAtSlVxgAcA/Cnjtnzx6SWnwUwm0PTAaBHv1+hc8j5YzWAm3P47xCR34r4FQWSS0geCkT+F5K7Sa53J03Xsp7kcyRPBvQc1AnZnfTJANkgyaXuZPGalqoGi53eRELyhCHZR9JtGS2hrYPkkNF23FUbyS2GYJLktW4EJUHyOpJ1o/H2mLYdkRzbzPmQiPxaXGo1EJFTAD40P1vNQcQGYLM5/ziyXSPxkTmP6gFRCMy2G92MO4HkJrs6eRqfMsa73Iw7gWSX0fhvTLvLIgyvANCZ+GlcRKYy6vfrkIkdXrGYBTAiIqOhQhGZIjkBYJn+1EVymYhMZBnNDYDu6JKopVUkeT+AAwCq6iFTJB8QkeGU8loiAFDtmQGI+ZdWBUjSsKtC56G2d2WUW21W+zwsJABnUuoBwLcR9soii8MGwPbeeYgZAnaPn9WlXtMN1taK5oDDypEGqy33/kRMAKwjqbs5EZkF8GqEzapAc557ORzzL0UHoAVgteX61w5AhFFbx3azVkIlAbDj6JLrATYAi6oHxKwC0QEg2QHg2YLL4BiAAaf7eIVXgZgAFMEzAF5ZQLstAO521hIF74uVWxvcrjS8AzAIIHWnmIE3nXVEw3UIiMgwyZsKbofHRORLTx1F4D0HQPfrwT17K8J7CPzv0A5AswU4o/BF22ILQKc5n85rsNgCYCf13AC4rwJe0Ce89wK4B8AmAFcnUm5WJh6hZyHr9h0QGYDC19dlQLIbwNMA9gBYU8LUNIBv8irFBKDwDmuhIHkNgH0A7nQwd0hE6nmVWiYAmuNzQDNAymIGwPMxFVtpCLwccP6s9oiDAE4kUm7GRaRGsg/AZ5qal8SAiHztoorkNvPMbb+L4Ys5+gPPH/eTTH2wQbKP5M+cj7e8kyMeMgSfuBm/wPGC4fg+K/Umw/l33PODSN5nSL5wJZjj+NxwPJVRN835vVUlR91iiI462xeSNcPRl1K3sc4nSJPwSzyYs99j7I+HxnBTnFfiXkN4ztl+v7E/715C05zHhS5qc4JXO9rfbGyPmPJKnc+9qBERAvjR/HxbWeIEUhMwdC4YDqzz7wLY4ZEyH3tVd8ScP1iWOAH7CHsSFzt/vSl3cz4aJB8x3e80yV4n2w8b20Pa7UcD3d5/nY8U2U3ydyPmfQ8xJLcbu1+1lPMJoXsCot4umzIX6F0hNNd5FdpJciQg7juSTyz0jQ2SjzbT+aIvTKzT3dcNgeJpfVniBwB/6U7unB7/6Hs+IdwFYHdK2V4AOxs64eWB5DpNR68ag03v9mkguZLkGyRnKnL+dX3U3trQF6he0u2rB/4m+XgjffB8cfIqABv1qq0ncSzXl5+6U5rWAZzUG5ifisi4l6Y22mgjF/8Bx9lG9AtNAMQAAAAASUVORK5CYII='
    'carpeta' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAADkklEQVR4nO2bvYsdVRiHn3PzuUE3uxttDAYRgh8YQhJtUpliNeJ/YJMinYUWtrb+A1aChSCksIsiGwhZkyqFQVFDZFP4QYJRBDcmyCYh7j4WzsLsuzM393Nm773zwLD8Zs6c+76/OefMxzkLDQ0NDQ0NE0vqtKA6DRwDDgP7gGlgL7Cn5JTfgWvAYkrpp8GFXCFqSz2lXlFX7Y019SP1sbrz6Qp1Rr3YY9JFLKlP151XR2TJfz3A5Nf5RX227vzybBoD1BawCLwaDq0C3wPfAjeAu9n2T0ndB4BTwKGw/yZwYsuOC1mfjyyqB3qoa5f6WUF9N9WDw8mgT7IBLya/u4/6tqmfFphwS31xsNH3iTodRvuHvVz5gnpb6icFJvypnhhM9L2xPeijQCunf0gp3ej3R1JKa+rpbBw5nTv0JLCoXgP+AFaAB11UvQYsA7ezbRlYyuIuG5vKUd8NV+jjritpX39SP+zgbtEvD9Rz6puPiqkV9L6g+776eVJKppTeAd4HHg6y7sBO4CTwpXpefaKsYDRgb9B3hxFdSumD7LH6QpdNvhfmgctqvLhQMAZUYgD/m3AVmFd3Zu8X6+8Vu7qoZjswm9v2A0eA50K5g8CZrFWUo54JfemtnrKrGfWQeqFgbNhkQOwCUa8NN9ThkLWuk8BX4dDbsWxMOD4aO/jwqiGl9C/wXtg9r07ld4xlC1gnpfQd8HNu1+74bhITHke+Cfr5vJgEA24FveF2OAkG3A56Ni8aA6qNpRbuBP14XkyCAfFO1ioVY0pjQNCNAaViTJl4A9rSGFB3AHXTGFB3AHUTDYgfQDpeP7CFafuN41EfQMahhXRlQGwBE2dAbAET1wVWg47zBqPItqDbGhAnQqaHE1OlxMmeDd8HogHLQc8y+sQcNnwhiga0/Xw0oswE3daAv4LeP5yYKiXmsKGVRwOuB310ODFVystBL5WWVPeo98KE4pGhhzgk1GMhl5U4NVZ00hfhpIvqjsqiHhDqDvVSyOVsJye+XjCtfEkdme6QXfmYvOp8LFv4pKcuAG8UHPoVuAL8lo2mfwP3sr91MANM5RZIPAW8AjxTUHYhpbRpzVCZAXPA5YKVFqPKdeB4Sik+5xS/7GQFjwPnKglvuCyUJd8R6mvq5wV3h63Minq2qM9HuvmHiSngJeAFYC7rc3PZooP4vF0Vd4D7YbHkj8DVlNL9mmJqaGhoaGgYFf4Ds+kqnuzQ3yYAAAAASUVORK5CYII='
    'descarga' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAC6UlEQVR4nO2aPU8UURSGzywkVBojhcHCQhMwlhQUUNgYRAPxszEEP/+CsfajMzGoFWqlP0ITeyiMrRGJiQlZWjEGUWB3HwsvuJzcnZ2duTsHkvskU9zdM2fe953dmXtnVyQSiUQikdIBJoEVt01a6ykdoMp/qlY6EqsDA+wSkiQmWioWB91LxACsBVgTA7AWYE0MwFqANTEAawHWxACsBVgTA7AWYE0MwFqANTEAawHWxACsBVgTNABgDBgL2bPM/oUAZpue8s5lqN9Fhvq5pvLZYMJDAawpT7fb1GcOALijyteCGygKsKBErgPDKfWZAgCGXa9mFrpmJC/AIPBTCV0BjraobxsAcARY1mcfONV1Q3kAprUxYB7o89SmBgD0uX0110ozlAfgiUf0a09duwBeefo8Ls1IXoAe4J1H/F1V1zIA4J5n/7dAT+mG8gAcBD4pAw3gVlONNwD3NWqotxeBQ2aG8gAMAavKyCYwJS0CAC4AW+qtVWDQ2k8ugNPAb2VoA7ji+YhPAX88tWesfRQCuArUlTF9ln2v1YDL1vqD4GZyOoQ0asBNa91BAWacsXZsAdPWeruCu8j9SDG/un2RNAcYAJ66bSBg3xPAR4/5D8DxgMcppl9NQ+dDCXO9K8Al4DnwDLgIhH42kUl/yz8mATUR2Z55NUSkN0mStuv2vQCQiEit6YFPPUmSXl9tWuqJqjP7R1kOKspbyxOXFkBdjffHPPwfWqv2skNaAL/U+EAxTaWita63KkwL4JsanyymqVSG1Fh72SEtgM9qPFNMU6ncUOPFjjsAE+o+vQmMBpPYJYARt4hqZjxPowrwVTWqAiNdUR4AZ35Faf7ibou5Gp73LGI2gBfAKNAf3EXnGvudlpeeM18HJooe4FHK3H2vcz9EwhXgYYfLWWvqwIOg02vgHLBk7SwDS8DZrL46uji4i8m4iFx384JjInLY8Ffmhoh8F5Fld6t7IyLv98uaJRKJRCLW/AWE38db2w9+4QAAAABJRU5ErkJggg=='
    'reciclar' = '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'
    'cpu' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAFN0lEQVR4nO1bS29bRRT+poGkCEgJQm1JFzQ7JMQrpAIcBKEsYEWR6AIhkOiCRdUFKQ8h8QNQ0y76+AONiliBULtomyWLJikLouYPEAeVRwEpggZRG+KPBcf0+mSuZ+beGdtV/UmWPPacc745dx7HZ46BPvroIxVIbiF5mOQsyakAuSmROUxyS1qWCUFymjdRI7nbQ2a39G1iOiXH1N59JvN+EMC4h8y49LXpiI7UDtD6BzxkdJ+kHG/d9RUJd6RQSnIIwAiAYfXVBEmX+IRqD5PcCWDNGFOLyxQwZRWQ3AVgH4BJAI8BGANwdxx6m/AngBUAywAWAJwzxvyQyFZ7kNxDco5kg91Dg+RFknrWJB34AMljXR64RoPkUZI+m2wLgpaAGPgSwGuOrjUAa/K6C8AQgB/ldcMhuxXAqLxqAP6S/WRE9LTDWQD7jTEbIePyhjx5G+ZJvk+yQvLeJMb/sz9McpLkByQXcrjMpDK+xzLtV0i+kMSgH6cpklXLcvAJuIKNzSlDVZI7ohsK57XD4oQLsY3ssjz9rj15DZJ7FbcNkqMxDRzSaz6a8kgguag4HvSR8w2Fn1Xtr8IpJofmVPER8nXAk6q94CnXSSyq9uPRNJNcV9NrWzTlkUDyPsXxeizFQ0qxK5DpGkjeUFwHXTI+S+B+1V4rTnEzJLQ+KbNsnuSDJdT9rtojLoGWn8OSf3sPwNMZ5+iftNEcIKH1GQBvykcVAB8DKJoGWwOwPdOezSyFBoBvAJw0xjTyCE3Tje8KktO2Bkh+btF/ooROHRDZ0OJcvQR8dk7nuvIgqp98EysAysTyPgme/DFKbF1zeFAfN0GQJ/+ZRe8qybGSui87uNd0er7FY8aYr0k+LJnZ5ux4StZlE7+WIDgAYBbAW+qr7wFMGWNWiurO4TYD4Ft53wCwFGyD5D7lxbNFmKV88hkb55TuV10yPseg7mPfQdsTS/3k87g5x5fcAR0cvI1bFAfotJkzr/1/x84OHqkcUAgxBi/pr8lUHOHpAP3EfROpJyyDrwJ43jV42TDPALgE4BLJ4542g5erjwOCp5XggGpX5cmvthPKBElvZz5+19NmTzlgOfM+dPA6QlzOEdEIdsCm0FHOZB0ItTOSh/2ZAOqY6wqrzeCrAN7wtKm5VeSeEl6BUCdC4Ry7UYKkIqGwVnDaoYAkr8YaeMaubfArJB8K1HPVg//prIyeMj5r7e8QUh6kKzmnhXPPsOAfjz4tY9R7wCk55nRC5OVMn9QpsaKDh9wlZjEHQCdETgVpJLlTTaGfCxBz2TguKbGF0Gmv9PyiuG73EHMqHdQbSWmliWDZwO90yTiPNGNMXSozmhjs1bS4ylatG2Oc+5Xvma7PzkfC6HUEj6q2V+6ySFQHy1VZL0DXE3pFj74O0Fdhr3vKdRKaU7zru5zrce/a39Qg+ZLitlHygsVq5KIyUpX6va5CjulVxe18CkMTlllQJflidGP+nPZaBt8gqW+zoxk8SjsWSX5I8rmURyTJbWLjozY/fI6E6ExVJlfPlMltzZTJ/QbgD4fsMIAHpEyursrkXLdSacvkcPOn60wPFkoeKVIoWcYR4yQvyI7bLWyQPF9mzccolh6VYumKXDyOAbinrN4crGeKpeelWPqnMgpLO8AGqcwYkbT4K5mvPgVwxSH+BIBPMu05AO9IuXw9Ntck/xcQotcsdTpXjDFftJO1/J/gujHmWnSSgtv+HyOpHaDT0j7Hk+4TfBkbgtQOuJx5Xwew5CGzJH1tOm4t3PZ/nOyjj97Hv/M3KfqMeuBgAAAAAElFTkSuQmCC'
    'computadora' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAADY0lEQVR4nO2aTYscVRhGzx1JYvyekUGDmBj8GN2IKAn4sRTElSgEghv9BYbs8g9isjFIlrp3Z7LUhQtBXBiThaCIiyw00Ri0I6NxwszkuCmh+rXqdsfpqprurgNN80zVrX7eZ25V3ap7oaenp6dnfknj7KTeC7wKPAc8BSwCS8X3PcDu5q1Wch1YBX4HBsX3d8A54JOU0h9bOrq6V/1QveH0saZ+oD6cq7G2B6ivAB8B920pxe4ZAIdTSp9WbawMQH0B+AzY1bi9dlgHXk4pfR43/CcAdTfwA/BQ2PQ98DFwHrhcOudWU0p/NWq/BvVO4O7iWrRYeH4WeAN4Iuz+I7CSUvp71EGPhnNpU31HXWi0mgmiLqhHCu9ljozT+EJo9G4rrhtAPRlqOTeqwYOhwbp6f2uOJ4y6rG6U6rmpLpf3id366aC/Tin91rzVZkgpXQUulP8EPFPeJwawN+hvm7PXGt8Eva8sYgCxu//ajKdWuRr0UlnEABaDHjTjqVWuBT1U46gAYuNpJP4TswHEh5rrzXhqlVjDUI0xgKhvNuOpVQx6oVbMaACxhj6AWjGjAWwGnQ1gFonXgKEn4HkIIEsfQNcGuqYPoGsDXRMDyI6appTbgh66LY667481cbLNydY4KoBZ6AF9AEFnA1gPemcznlplR9AbZREDyL48mFKWgh6qcR4CyL7mGxVATG8aiZO7Q6/5YgBXgn60GU+t8ljQv9Tuqa6EmaGBGi8iU4O6U70Wano812BB/Tk0ONyq6wmivhlquaTmB3fq6dDoirrSmusJoT5ZeC/z/jgN91csiVlVj6sH1G07Nii6/EH1ROG5zJq6L7apWyFyDDhe8zvrxXTToPisAX9WDKJyLAP7Sw8qm8DFimmsHDuAu4DbSwsklisGPv9yLKV0Yqwjq6niVJhmTo8892uCeFu93LX7LXBJfStX48hU1DuA14HXgAPAI7ecZLtcBL4CzgJnUkrZ6b1b7hZFIIulz65isWR88VDH88DRmm3vAV+OeZyNYpHkjdJCycHIRVBdox7KdNlDbfuZhef9LdEH0LWBrukigD2ZbQ+06KNdisHVS8W9uY6f1Bf/16BlO6DuUb+oWKI6CTaLY+d6ULeopxooPHJqkp7n/iI4Ueb+FOjp6enpmTL+ATmonXBUxfg3AAAAAElFTkSuQmCC'
    'rayo' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAEFUlEQVR4nO2bzYtXVRjHv0+ZlU6ZaJRogYyLBCukxsA2+YIu3IUYyoCLUsn6AyKjgly0jPIFjaIwUQpnIYJK0c7XhbYTzclZWGLQKDExOs3Mp81ZXE/nN3Nfzn35jb/P7vfcc8/zPc8957nnPvf+pA4d7musbgHAYkmbJT0l6ZKkA2Z2o25dlQC8C4xzL7eBtXVrKx1gI635G5hft8bSAJYAQxMEAGBnFVoeqMJJEuBxSUckzUyY70ja7zV9qWJp5QMY0Be42m8CPZ7tfN16owO8Fxj8fndsagcAWAH86w3yIvCoagxAJTkAmCfpoKRpCfOgpNfNbLgKDa0oPQDAQ5J+kDQvYR6X1Gtm18r2PxlVzIDPJL3q2T42s+MV+K4XYFMg6R0D/hf4KZcEgeeBf7xBDQBzWrSfOkkQeEzS95JmJMx3XNL7qwyfeYkeAMAkfSPpOe/QdjO7ENtf4wB2BNb93hTntX8OAFYBo95AzgEPpzi3vXMA8IykQ5IeTJgHJb1hZndj+YlNlAC4zc5hSU8mzOOSNpnZQAwfZRFrBuyStNyzfWBmJyP131yA3kDSO+ruBln6ab8kCLwQ2Oz8CjyRo6/2SoLAbEl93mZnWNIGM7sdR1755AqA28sfkNTtHdpqZhdzahn1fk9r0S4qeZ3skLTOs+0xs+8KaLkqicS7iheBn5xtIm5J+kXSvkq22cBaYMxbr2eA6RH6Ph1IqGkZBJbFGWVrgV3A757jm8CCSP33ACMFgvAH0BVDSyuB2zyHo8DKyD6WA/0FgrAli7+sOcCfYp+a2c8Z+5gQMzstqRvolrQwxSnrJW1L/H5Z0pdp/RXNtHOA1SnaDZjZ1Swdm1m/pP7J2gErPFN5Zb7AEsjCb4C/XS6qZ2Xg6fOtmD58h13AjQJBGAF6ImlZ4BJwkuvAjBSnF3L8irvl5OVUBA3T3a03yVie1+q5PpBwhc2tkpZKmp3Cx2uJOsG4pFlmNpTHt/O/W9J2z/yhmX2St89SAS54V2tpgb5CT5/BUntjAM57gnPlgayl9jQ0N2oe7hHbf/osXGpviwC44spXkhZ5h9qj1F50CeQttTeGIgEoUmpPQ6OXQBWl9sYGwF3hI2WX2hsbAEmfS/KXSnuW2rPmgFil9saQJQAxS+1paNQSqKPU3pgAuOn9daDU/naBUnszSLMEgI8C6/6LehRHZrIAAKsDm52zMUrtk1H7EgCeDWx2/pS03sxGyvZfawCAR9xmZ27CPOY+orxehYa6Z8AuV8ZO8r6Z/ViTnnII5QD3ibxPX9tudiYCOOENdB8w7Nkuuz9TTD2AnYGrnWQIWFK3ztIA5rs/QrViY90aSwdYA9zyBj4GvFOnrkoTDvC0pF73Ge1NSd+a2ZUqNXTo0OEe/gNLd9aPZF0zNAAAAABJRU5ErkJggg=='
    'estrella' = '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'
    'limpiar' = 'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAYAAACqaXHeAAAABmJLR0QA/wD/AP+gvaeTAAAE2ElEQVR4nO2aa4gWZRTHz6h4yXItumC5ZZdFitKSSlqzG6F9UKxEwiDJKPomfejKKpEV3UsoK6iWNmgjyrbCSCqhi12IENcoMbCyMtvajLVWZdd9f33ovDmdnpl33pln3tlifvB+mOed55z/mXnmuZ1HpKSkpKSk5H8HsADYob95RetpKMA8YIAD/FC0JpG/hJ0JvA/0AM8Ah+Xg4wJgD/+k+AcAjAd+NMI6PPs4G9htfAwBi3z6SSvufP7Nzx7tnwr0GvsV4HpfPjIBTDbfJcC7nmyf6GhdADf7sO8N4CZgUMX1AjM92DwG+NoR/Eo/qj0DHK0d1XgPtg4HvnAE/5gftclETAHaVUgfsAFoA0bn7HcC8Jkj+OeAEXn6DotY6Oh1q2wGmnPyOw54z+GzCxiVh0+XiCkxwVdZDwSe/Y4G3nD4ehsY49NXLSHtNYKvMtejz5HAiw4fHwMH+/KTVIztfK4BmoBXTfntnvwFwFOO4LuBQ334qFdQnxHSpOXXmfKnPfl70BH8V8BRPuynEbTBiOkCrgW+MeXLPPi60xH8d8BxfqJJJ6rNIcoyCJyc0c8yh90eYKq/aNIJG6NDXRx3ZPRxtc7nw/wGnO4vkgwAzTr8uN78yixjMnA5sN/Y/QOY5TOGzGO0jvNzRWSmiDSLSLeIvBMEwZYMNueIyOsiEh7XB0RkfhAEb2XVPKwBWvVNhxn4z29rARN1lFgL7AR2AZ8DN1ZncMBZERsai4sQPEq/w0XAhJQ2xgKXAS8De2M6y83AnGG1oQF0hITsAV7SN3hS3PweaAGWAp0J1gphbIdHIzY04gLZKyJjI/7uF5FtIrJLRPZr2SQROUFExnnSdlcQBCs82aofnWz4ZiuwAjhF+4TnI+7rLCzw0APY6Cno74FVru0vXeB0OOr0AEcWE/kBcWuNqNd00vNLjYB/Bdbpmz4nye6M9heW9sZEGi1qlRG0PPTfEcB04ELgYuAivU69LAUeMP4qwERvAaUQZJe1L+TsLwA2GZ/n5ulTRCSueX5prmfkKSQIAkRkuyn2njqzxD2ATSIyGLpuaUDHZJv87pz9RT+AIAj6RWRjuEhEZuesZ7K57snZX2wLEBH5wFzPr8c4MAP4SBc3j9S4d6SuJv8ucnwSjcWR0OxNssbXNcDdoTRYldaYOlPNvT95D6hedBvazggXxNzfBNyiqz0XcQ9gsbl3XW6B1QPwuBG2HhihCYpJwGzdt3sT2BcReAV4tIaf1abOvY2LMgZgWkRQSdmeJDkCfGvqeUuoZAb4MEXgfcA9wCEJ7E83dX9vaJqrFsAldQS+Bbi1mihJaH+5sfFKvhGlwDFNrWgH2a0p6RvS7NXrzpNNpizNJ4oMAGc4hrWurNlf4Apjsz+P02NeAO53NPmHMtr81Nhb7U+xZ3To+8TxEO5L0xIcb38IaMlHvSeAYyNOZHXWk6PXIy47jI01+ar3BHCa7utbtsbN9oyNJ03dfcP+7YfRhY5rylsBno0bEYCrHPUyJVILATheszsuhnSUaDV1ZmlPb1uOr+30xqIntp5wpLHDbAMeBpZoejtMPzCt6DgyA5wX0xriWFK0dm/oKnFhxFDp4raiNeeGtog1jrP76OfSVrTGhgAcBFyq5wp36u/KonWVlJSUlJSI/Am+ZiN+vcyDKwAAAABJRU5ErkJggg=='
    'config' = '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'
}

# Iconos como imagenes (se tinen del color pedido, con cache)
$script:IconoCache = @{}
function Icono([string]$nombre, $color, [int]$tam = 20) {
    if (-not $IconosB64.ContainsKey($nombre)) { $nombre = 'defecto' }
    $ck = "$nombre|$($color.ToArgb())|$tam"
    $b = $script:IconoCache[$ck]
    if ($b) { return $b }
    try {
        $bytes = [Convert]::FromBase64String($IconosB64[$nombre])
        $ms = New-Object System.IO.MemoryStream(, $bytes)
        $orig = [System.Drawing.Image]::FromStream($ms)
        $bmp = New-Object System.Drawing.Bitmap($tam, $tam)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        $g.SmoothingMode = 'AntiAlias'; $g.InterpolationMode = 'HighQualityBicubic'
        $cm = New-Object System.Drawing.Imaging.ColorMatrix
        $cm.Matrix00 = 0; $cm.Matrix11 = 0; $cm.Matrix22 = 0
        $cm.Matrix40 = ($color.R / 255); $cm.Matrix41 = ($color.G / 255); $cm.Matrix42 = ($color.B / 255)
        $ia = New-Object System.Drawing.Imaging.ImageAttributes
        $ia.SetColorMatrix($cm)
        $rect = New-Object System.Drawing.Rectangle(0, 0, $tam, $tam)
        $g.DrawImage($orig, $rect, 0, 0, $orig.Width, $orig.Height, [System.Drawing.GraphicsUnit]::Pixel, $ia)
        $g.Dispose(); $orig.Dispose(); $ms.Dispose()
        $script:IconoCache[$ck] = $bmp
        return $bmp
    }
    catch { return $null }
}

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

# Fondo tipo "vidrio": base oscura + manchas de color suaves (violeta/azul/celeste)
# para que las tarjetas semitransparentes tengan color detrás.
function Pintar-Manchas($g, [int]$w, [int]$h) {
    if ($w -lt 1) { $w = 1 }; if ($h -lt 1) { $h = 1 }
    $g.SmoothingMode = 'AntiAlias'
    $bb = New-Object System.Drawing.SolidBrush($cFondo)
    $g.FillRectangle($bb, 0, 0, $w, $h); $bb.Dispose()
    $manchas = @(
        @{ cx = [int]($w * 0.10); cy = [int]($h * 0.00); r = [int]($w * 0.42); col = $cViol;            a = 78 },
        @{ cx = [int]($w * 0.94); cy = -[int]($h * 0.06); r = [int]($w * 0.44); col = $cAcento;          a = 72 },
        @{ cx = [int]($w * 0.82); cy = [int]($h * 1.04); r = [int]($w * 0.46); col = (Color '#38bdf8'); a = 44 },
        @{ cx = [int]($w * 0.04); cy = [int]($h * 1.02); r = [int]($w * 0.40); col = $cViol;            a = 38 }
    )
    foreach ($m in $manchas) {
        $rr = [Math]::Max(1, $m.r)
        $ruta = New-Object System.Drawing.Drawing2D.GraphicsPath
        $ruta.AddEllipse(($m.cx - $rr), ($m.cy - $rr), ($rr * 2), ($rr * 2))
        $pgb = New-Object System.Drawing.Drawing2D.PathGradientBrush($ruta)
        $pgb.CenterColor = [System.Drawing.Color]::FromArgb($m.a, $m.col)
        $pgb.SurroundColors = @([System.Drawing.Color]::FromArgb(0, $m.col))
        $g.FillPath($pgb, $ruta)
        $pgb.Dispose(); $ruta.Dispose()
    }
}

# Color de fondo real detrás de un control (saltea los transparentes)
function Fondo-De($s) {
    $p = $s.Parent
    while ($p -and $p.BackColor.A -lt 255) { $p = $p.Parent }
    if ($p) { return $p.BackColor } else { return $cFondo }
}

# --- Fondo vidrio continuo detrás de las tarjetas (sin "marcos") ---
# Paneles que pintan manchas de color. Las tarjetas copian ese fondo en sus
# esquinas para que el color sea continuo.
$script:PanelesBlob = New-Object System.Collections.ArrayList
$script:BlobCache = @{}
function Blob-Bitmap([int]$w, [int]$h) {
    if ($w -lt 1) { $w = 1 }; if ($h -lt 1) { $h = 1 }
    $k = "${w}x${h}"
    $bmp = $script:BlobCache[$k]
    if ($bmp) { return $bmp }
    foreach ($v in $script:BlobCache.Values) { $v.Dispose() }
    $script:BlobCache = @{}
    $bmp = New-Object System.Drawing.Bitmap($w, $h)
    $gg = [System.Drawing.Graphics]::FromImage($bmp)
    Pintar-Manchas $gg $w $h
    $gg.Dispose()
    $script:BlobCache[$k] = $bmp
    return $bmp
}
# Busca el panel con manchas que está detrás y calcula el desplazamiento
function Ancestro-Blob($s) {
    $c = $s; $ox = 0; $oy = 0
    while ($c) {
        foreach ($b in $script:PanelesBlob) { if ([object]::ReferenceEquals($b, $c)) { return @{ Panel = $c; X = $ox; Y = $oy } } }
        $ox += $c.Location.X; $oy += $c.Location.Y
        $c = $c.Parent
    }
    return $null
}
# Limpia el fondo de un control copiando las manchas del panel de atrás
function Pintar-Fondo-Heredado($g, $s) {
    $a = Ancestro-Blob $s
    if ($a -and $a.Panel.Width -gt 0 -and $a.Panel.Height -gt 0) {
        $bmp = Blob-Bitmap $a.Panel.Width $a.Panel.Height
        $g.DrawImage($bmp, [int](-$a.X), [int](-$a.Y), $bmp.Width, $bmp.Height)
    }
    else {
        $g.Clear((Fondo-De $s))
    }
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
    Pintar-Fondo-Heredado $g $s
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

# Tarjeta tipo vidrio oscuro: al pasar el mouse brilla el borde y se agranda un poco
$script:TarjetasBrillo = New-Object System.Collections.ArrayList
$script:TarjetaHover = $null
function Pintar-Tarjeta($s, $g, $col = $null) {
    $g.SmoothingMode = 'AntiAlias'
    Pintar-Fondo-Heredado $g $s
    if (-not $col) { $col = $s.BackColor }
    $hov = [object]::ReferenceEquals($script:TarjetaHover, $s)
    $m = 3; if ($hov) { $m = 1 }
    $w = $s.Width - 2 * $m - 1; $h = $s.Height - 2 * $m - 1
    if ($hov) {
        for ($k = 1; $k -le 3; $k++) {
            $gl = Ruta-Redonda ($m - $k * 0.5 + 0.5) ($m - $k * 0.5 + 0.5) ($w + $k - 1) ($h + $k - 1) (14 + $k)
            $lap = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(70 - $k * 18, $cAcentoSuave), 2)
            $g.DrawPath($lap, $gl); $lap.Dispose(); $gl.Dispose()
        }
    }
    $ruta = Ruta-Redonda ($m + 0.5) ($m + 0.5) $w $h 14
    $base = $col; if ($hov) { $base = Aclarar $col 8 }
    Pintar-Metal $g $ruta $m $h $base 9
    $bc = [System.Drawing.Color]::FromArgb(70, $cBorde); if ($hov) { $bc = [System.Drawing.Color]::FromArgb(230, $cAcentoSuave) }
    $lap = New-Object System.Drawing.Pen($bc, 1.2); $g.DrawPath($lap, $ruta); $lap.Dispose()
    # línea de luz arriba (efecto vidrio)
    $lap = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(40, 255, 255, 255), 1)
    $g.DrawLine($lap, ($m + 14), ($m + 1.5), ($m + $w - 14), ($m + 1.5)); $lap.Dispose()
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
    [void]$script:TarjetasBrillo.Add($c)
    return $c
}
# Se fija qué tarjeta tiene el mouse encima (se llama desde el reloj)
function Revisar-HoverTarjetas {
    $pos = [System.Windows.Forms.Control]::MousePosition
    $nueva = $null
    foreach ($c in $script:TarjetasBrillo) {
        if (-not $c.Visible -or -not $c.Parent -or -not $c.Parent.Visible) { continue }
        try { if ($c.RectangleToScreen($c.ClientRectangle).Contains($pos)) { $nueva = $c; break } } catch {}
    }
    if (-not [object]::ReferenceEquals($nueva, $script:TarjetaHover)) {
        $vieja = $script:TarjetaHover
        $script:TarjetaHover = $nueva
        if ($vieja) { $vieja.Invalidate($true) }
        if ($nueva) { $nueva.Invalidate($true) }
    }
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
        Log = $false; BtnTodas = $null; AlSoltar = $null; AlCambiar = $null; AlTocar = $null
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
        $iFila = [int][Math]::Floor(($e.Y + $t.Scroll) / $t.Fila)
        if ($iFila -ge 0 -and $iFila -lt $t.Vis.Count) {
            $zc = Lista-ZonaCarpeta $s $t.Vis[$iFila]
            if ($zc -and $e.X -ge $zc.X1 -and $e.X -le ($zc.X2 + 2)) {
                $ruta = [string]$t.Vis[$iFila].D.R
                try {
                    if ($t.Vis[$iFila].D.Dir) { if (Test-Path -LiteralPath $ruta) { Start-Process explorer.exe -ArgumentList ('"' + $ruta + '"') } }
                    elseif (Test-Path -LiteralPath $ruta) { Start-Process explorer.exe -ArgumentList ('/select,"' + $ruta + '"') }
                } catch {}
                return
            }
        }
        if (-not $t.Checks) {
            $i = [int][Math]::Floor(($e.Y + $t.Scroll) / $t.Fila)
            if ($t.AlTocar -and $i -ge 0 -and $i -lt $t.Vis.Count) { & $t.AlTocar $t.Vis[$i] }
            return
        }
        $i = [int][Math]::Floor(($e.Y + $t.Scroll) / $t.Fila)
        if ($i -ge 0 -and $i -lt $t.Vis.Count) {
            $t.Vis[$i].M = -not $t.Vis[$i].M
            Lista-BotonTodas $s
            if ($t.AlCambiar) { & $t.AlCambiar $t.Vis[$i] }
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
# Zona (a la izquierda del tamaño) del mini botón "abrir carpeta" de una fila. $null si el ítem no tiene ubicación.
function Lista-ZonaCarpeta($c, $it) {
    if (-not ($it.D -is [hashtable]) -or -not $it.D.R) { return $null }
    $w = $c.ClientSize.Width
    $b = Lista-Barra $c
    $derecha = $w - 8; if ($b.Hay) { $derecha = $w - 18 }
    $pillLeft = $derecha
    if ($it.E) { $pw = ([System.Windows.Forms.TextRenderer]::MeasureText([string]$it.E, $fChica)).Width + 14; $pillLeft = $derecha - $pw }
    $x2 = $pillLeft - 8; $x1 = $x2 - 24
    return @{ X1 = $x1; X2 = $x2 }
}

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
        $zc = Lista-ZonaCarpeta $c $it
        if ($zc) {
            $cyf = $y + [int](($fila - 24) / 2)
            if ($i -eq $t.Hover) { $rutaH = Ruta-Redonda $zc.X1 $cyf 24 24 7; $g.FillPath((Pincel $cPanel2), $rutaH); $rutaH.Dispose() }
            if ($fIconos) {
                [System.Windows.Forms.TextRenderer]::DrawText($g, ([string][char]0xE838), $fIconos, (New-Object System.Drawing.Rectangle($zc.X1, $y, 24, $fila)), $cAcentoSuave, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, NoPrefix')
            } else {
                $rf = Ruta-Redonda $zc.X1 ($cyf + 5) 22 14 3; $g.FillPath((Pincel $cAcentoSuave), $rf); $rf.Dispose()
            }
            if ($limite -gt $zc.X1 - 10) { $limite = $zc.X1 - 10 }
        }
        $col = $cTexto
        if ($it.TC) { $col = $it.TC }
        $yt = $y; $ht = $fila
        if ($it.S) {
            # Segunda línea: qué es y para qué sirve
            $yt = $y + [int](($fila - 38) / 2); $ht = 20
            [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$it.S, $fChica, (New-Object System.Drawing.Rectangle($x, ($yt + 20), [Math]::Max(10, $limite - $x), 18)), $cTexto2, $FlagsTexto)
        }
        [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$it.T, $c.Font, (New-Object System.Drawing.Rectangle($x, $yt, [Math]::Max(10, $limite - $x), $ht)), $col, $FlagsTexto)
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
    $p = @{ Botones = @{}; Paneles = @{}; Actual = $null; AlCambiar = $null; Orden = $nombres }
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
        $b.BackColor = [System.Drawing.Color]::Transparent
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
        $sub.BackColor = [System.Drawing.Color]::Transparent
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
# Cambia el texto de una pestaña y acomoda el ancho de todas, para que nunca se corte en dos líneas
function Pestana-Texto($p, [string]$n, [string]$texto) {
    $b = $p.Botones[$n]
    if (-not $b -or $b.Text -eq $texto) { return }
    $b.Text = $texto
    $x = $p.Botones[$p.Orden[0]].Left
    foreach ($k in $p.Orden) {
        $bb = $p.Botones[$k]
        $bb.Width = [System.Windows.Forms.TextRenderer]::MeasureText($bb.Text, $fNegrita).Width + 26
        $bb.Left = $x
        $x += $bb.Width + 4
    }
    if ($p.Actual) { $ba = $p.Botones[$p.Actual]; $p.Ind.Location = New-Object System.Drawing.Point($ba.Left, ($ba.Bottom - 2)); $p.Ind.Width = $ba.Width }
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
$form.Text = 'Optimizador de PC'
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
$barraMenu = New-Object System.Windows.Forms.Panel
$barraMenu.Dock = 'Top'
$barraMenu.Height = 92
$barraMenu.BackColor = $cLateral
$barraMenu.Visible = $false
Doble-Buffer $barraMenu
$barraMenu.Add_Paint({
    param($s, $e)
    $g = $e.Graphics
    $r = New-Object System.Drawing.RectangleF(0, 0, 10, $s.Height)
    $grad = New-Object System.Drawing.Drawing2D.LinearGradientBrush($r, (Aclarar $cLateral 6), $cFondo, [single]90)
    $g.FillRectangle($grad, 0, 0, $s.Width, $s.Height); $grad.Dispose()
})
$form.Controls.Add($estadoBar)
$form.Controls.Add($barraMenu)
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
$btnColor = New-Boton 'Apariencia' 110 34
$btnColor.Visible = $false
$btnColor.Margin = New-Object System.Windows.Forms.Padding(0, 0, 8, 0)
$lblConexion = New-Object System.Windows.Forms.Label
$lblConexion.AutoSize = $false
$lblConexion.Size = New-Object System.Drawing.Size(300, 34)
$lblConexion.TextAlign = 'MiddleRight'
$lblConexion.Font = $fNegrita
$lblConexion.ForeColor = $cTexto2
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
$logo.Height = 136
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
    [System.Windows.Forms.TextRenderer]::DrawText($g, '- PC', $fDesc, (New-Object System.Drawing.Point(75, 50)), $cAcentoSuave)
})
$logo.Cursor = [System.Windows.Forms.Cursors]::Hand
$logo.Add_Click({ if ($script:VolverInicio) { & $script:VolverInicio } })

$menu = @(
    @('#GENERAL', 0), @('Rendimiento', 0xE945, 'rendimiento'), @('Juegos', 0xE7FC, 'juegos'),
    @('#MANTENIMIENTO', 0), @('Limpieza', 0xE74D, 'limpieza'), @('Internet', 0xE774, 'internet'), @('Windows 11', 0xE770, 'windows'), @('Seguridad', 0xE72E, 'seguridad'), @('Herramientas', 0xE90F, 'config'),
    @('#TU DÍA', 0), @('Productividad', 0xE823, 'productividad'), @('Bienestar', 0xE734, 'bienestar'),
    @('#PERSONALIZACIÓN', 0), @('Apariencia', 0xE790, 'apariencia')
)
# Mapa nombre de sección -> ícono nuevo (HugeIcons)
$script:MenuIcono = @{}
foreach ($parM in $menu) { if ($parM[0] -notlike '#*' -and $parM.Count -ge 3) { $script:MenuIcono[[string]$parM[0]] = [string]$parM[2] } }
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
        $al = $script:MenuIcono[[string]$s.Tag]
        if ($al) {
            $colI = $cTexto2; if ($script:SeccionActual -eq [string]$s.Tag) { $colI = $cAcentoSuave }
            $bmp = Icono $al $colI 20
            if ($bmp) { $g.DrawImage($bmp, 26, [int](($s.Height - 20) / 2), 20, 20) }
        }
    })
    $ico = New-Texto '' 26 0 30 44 $fNormal $cTexto2
    $ico.TextAlign = 'MiddleLeft'
    $txt = New-Texto $n 60 0 160 44 $fSub $cTexto2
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

# Botón "Inicio" fijo, debajo del logo (siempre visible, no se desplaza con el resto del menú)
$inicioFijo = New-Object System.Windows.Forms.Panel
$inicioFijo.Dock = 'Bottom'
$inicioFijo.Height = 50
$inicioFijo.BackColor = $cLateral
$inicioFijo.Cursor = [System.Windows.Forms.Cursors]::Hand
Doble-Buffer $inicioFijo
$inicioFijo.Add_Paint({
    param($s, $e)
    $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
    $act = ($script:SeccionActual -eq 'Inicio')
    if ($act) {
        $ruta = Ruta-Redonda 10 5 ($s.Width - 20) ($s.Height - 10) 10
        Pintar-Metal $g $ruta 5 ($s.Height - 10) $cPanel2 12; $ruta.Dispose()
        $bar = Ruta-Redonda 10 13 4 ($s.Height - 26) 2; $g.FillPath((Pincel $cAcento), $bar); $bar.Dispose()
    } elseif ($script:MenuHover -eq '__inicio__') {
        $ruta = Ruta-Redonda 10 5 ($s.Width - 20) ($s.Height - 10) 10; $g.FillPath((Pincel $cPanel), $ruta); $ruta.Dispose()
    }
    $colT = $cTexto2; $colI = $cTexto2
    if ($act) { $colT = $cTexto; $colI = $cAcentoSuave }
    $bmpI = Icono 'inicio' $colI 20
    if ($bmpI) { $g.DrawImage($bmpI, 26, [int](($s.Height - 20) / 2), 20, 20) }
    [System.Windows.Forms.TextRenderer]::DrawText($g, 'Inicio', $fSub, (New-Object System.Drawing.Rectangle(60, 0, 150, $s.Height)), $colT, [System.Windows.Forms.TextFormatFlags]'VerticalCenter, NoPrefix')
})
$inicioFijo.Add_Click({ Mostrar-Seccion 'Inicio' })
$inicioFijo.Add_MouseEnter({ $script:MenuHover = '__inicio__'; $this.Invalidate() })
$inicioFijo.Add_MouseLeave({ $script:MenuHover = $null; $this.Invalidate() })
$logo.Controls.Add($inicioFijo)
$script:btnInicioFijo = $inicioFijo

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
$pieLateral.Visible = $false   # cartel "Todo se puede deshacer" quitado a pedido del usuario
$menuBox.SendToBack()

$fIconoGrande = $fNormal
if ($fIconos) { $fIconoGrande = New-Object System.Drawing.Font('Segoe MDL2 Assets', 20) }
$xm = 16
foreach ($par in $menu) {
    $n = $par[0]
    if ($n -like '#*') { continue }
    $it = New-Object System.Windows.Forms.Panel
    $it.Size = New-Object System.Drawing.Size(112, 80)
    $it.Location = New-Object System.Drawing.Point($xm, 6)
    $it.BackColor = $cLateral
    $it.Cursor = [System.Windows.Forms.Cursors]::Hand
    Doble-Buffer $it
    $it.Add_Paint({
        param($s, $e)
        $g = $e.Graphics
        $g.SmoothingMode = 'AntiAlias'
        $g.Clear((Fondo-De $s))
        $n = $s.Tag
        if ($script:SeccionActual -eq $n) {
            # brillo suave alrededor de la opción elegida
            for ($k = 3; $k -ge 1; $k--) {
                $glow = Ruta-Redonda (6 - $k * 2) (4 - $k * 2) ($s.Width - 12 + $k * 4) ($s.Height - 8 + $k * 4) (14 + $k * 2)
                $lap = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(28 * (4 - $k), $cAcento), 2)
                $g.DrawPath($lap, $glow); $lap.Dispose(); $glow.Dispose()
            }
            $ruta = Ruta-Redonda 6 4 ($s.Width - 12) ($s.Height - 8) 14
            Pintar-Metal $g $ruta 4 ($s.Height - 8) $cPanel2 14
            $lap = New-Object System.Drawing.Pen($cAcento, 1.5); $g.DrawPath($lap, $ruta); $lap.Dispose()
            $ruta.Dispose()
        } elseif ($script:MenuHover -eq $n) {
            $ruta = Ruta-Redonda 6 4 ($s.Width - 12) ($s.Height - 8) 14
            $g.FillPath((Pincel ([System.Drawing.Color]::FromArgb(150, $cPanel))), $ruta); $ruta.Dispose()
        }
    })
    $ico = New-Texto '' 0 10 112 36 $fIconoGrande $cTexto2
    if ($fIconos) { $ico.Text = [string][char]$par[1] }
    $ico.TextAlign = 'MiddleCenter'
    $txt = New-Texto $n 0 48 112 24 $fDesc $cTexto2
    $txt.TextAlign = 'MiddleCenter'
    $it.Controls.Add($ico)
    $it.Controls.Add($txt)
    foreach ($ctl in @($it, $ico, $txt)) {
        $ctl.Tag = $n
        $ctl.Cursor = [System.Windows.Forms.Cursors]::Hand
        $ctl.Add_Click({ Elegir-Menu $this.Tag })
        $ctl.Add_MouseEnter({ $script:MenuHover = $this.Tag; $botonesMenu[$this.Tag].P2.Invalidate() })
        $ctl.Add_MouseLeave({ $script:MenuHover = $null; $botonesMenu[$this.Tag].P2.Invalidate() })
    }
    $barraMenu.Controls.Add($it)
    $botonesMenu[$n].P2 = $it; $botonesMenu[$n].I2 = $ico; $botonesMenu[$n].T2 = $txt
    $xm += 116
}

# Cambiar entre menú arriba o a la izquierda
function Poner-Menu([string]$modo) {
    $barraMenu.Visible = $false
    Cerrar-Menu
    Ajustar-Tamanos
}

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
$btnCancelar = New-Boton 'Cancelar' 80 24
$btnCancelar.Font = $fChica
$btnCancelar.Location = New-Object System.Drawing.Point(170, 156)
$btnCancelar.Visible = $false
$cabezaAct.Controls.Add($btnCancelar)

$txtLog = New-ListaLinda $false 20 $fLog ''
$txtLog.BackColor = $cLogFondo
$txtLog.Dock = 'Fill'
$txtLog.Tag.Log = $true
$txtLog.Tag.Vis = $txtLog.Tag.Items

$actividad.Controls.Add($txtLog)
$actividad.Controls.Add($cabezaAct)

function Log-Pantalla([string]$t) { Lista-Log $txtLog $t; Lista-AlFinal $txtLog }

function On-Dash { return ($script:SeccionActual -eq 'Inicio' -and $pestInicio -and $pestInicio.Actual -eq 'Estado') }
function Estado-Visible {
    $estadoBar.Visible = ($form.ClientSize.Height -ge 760 -and -not (On-Dash))
}
function Ajustar-Derecha {
    # El panel de la derecha solo se muestra mientras hay una tarea corriendo (el usuario no lo usa el resto del tiempo)
    $actividad.Visible = ($null -ne $script:Tarea)
    Estado-Visible
    # El panel de la derecha apareció o se fue: hay que volver a repartir el ancho (si no, quedaba cortado o apretado)
    Aplicar-Layout
    if ($script:DespListo) { Refrescar-Desplazables }
}
function Ajustar-Tamanos {
    $resto = $form.ClientSize.Width
    Estado-Visible
    if ($lateral.Visible) { Ubicar-Menu }
    $actividad.Width = [Math]::Max(285, [int]($resto * 0.31))
    $ancho = $actividad.Width - $actividad.Padding.Left - $actividad.Padding.Right
    $antes = $barra.Width
    $barra.Width = $ancho
    if ($antes -gt 0 -and $antes -ne $ancho -and $relleno.Width -gt 0) { $relleno.Width = [int][Math]::Min($ancho, $relleno.Width * $ancho / $antes) }
    $lblPaso.Width = $ancho
    $lblFalta.Width = $ancho - 150
    $lblTiempo.Width = $ancho
    $btnCopiar.Left = $ancho - $btnCopiar.Width
    $btnCancelar.Left = $btnCopiar.Left - $btnCancelar.Width - 8
    Aplicar-Layout
    if ($script:DespListo) { Refrescar-Desplazables }
    if ($capa.Visible) { $capa.Size = $form.ClientSize; Centrar-Capa }
    if ($capaCand -and $capaCand.Visible) { $capaCand.Size = $form.ClientSize; Centrar-Cand }
    if ($capaColor.Visible) { $capaColor.Size = $form.ClientSize; $cardColor.Left = [int](($capaColor.Width - $cardColor.Width) / 2); $cardColor.Top = [int](($capaColor.Height - $cardColor.Height) / 2) }
    if (On-Dash) { Lay-Inicio }
}


# ==========================================================
#   ESTADO SIEMPRE VISIBLE (arriba)
# ==========================================================
$tarjetas = @{}
foreach ($nt in @('Procesador', 'Memoria libre', 'Disco C libre', 'Prendida hace')) {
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
    $icoT = @{ 'Procesador' = 0xE9D9; 'Memoria libre' = 0xE964; 'Disco C libre' = 0xEDA2; 'Prendida hace' = 0xE823 }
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
$infoPC = New-Object System.Windows.Forms.Panel
$infoPC.Size = New-Object System.Drawing.Size(260, 76)
$infoPC.BackColor = $cFondo
$lblModelo = New-Texto '' 6 4 250 22 $fNegrita $cTexto
$infoPC.Controls.Add($lblModelo)
$lblActualizado = New-Texto 'Se actualiza sola' 6 26 250 20 $fChica $cTexto2
$infoPC.Controls.Add($lblActualizado)
$btnActualizar = New-Boton 'Actualizar' 110 26
$btnActualizar.Location = New-Object System.Drawing.Point(6, 48)
$btnActualizar.Font = $fChica
$infoPC.Controls.Add($btnActualizar)
$estadoBar.Controls.Add($infoPC)


# ==========================================================
#   Ayudantes para armar secciones
# ==========================================================
function Nueva-Seccion([string]$nombre, [string]$titulo, [string]$desc) {
    $p = New-Object System.Windows.Forms.Panel
    $p.Dock = 'Fill'
    $p.BackColor = $cFondo
    $p.Visible = $false
    Doble-Buffer $p
    # Fondo tipo vidrio con manchas de color
    $p.Add_Paint({
        param($s, $e)
        Pintar-Manchas $e.Graphics $s.Width $s.Height
    })
    [void]$script:PanelesBlob.Add($p)
    $p.Add_Resize({ $this.Invalidate(); foreach ($hijo in $this.Controls) { $hijo.Invalidate() } })
    $opciones.Controls.Add($p)
    $p.Controls.Add((Reg (New-Texto $titulo 0 0 400 40 $fTitulo $cTexto) 'full'))
    $p.Controls.Add((Reg (New-Texto $desc 0 40 400 24 $fDesc $cTexto2) 'full'))
    $secciones[$nombre] = $p
    return $p
}

function Agregar-Subtitulo($panel, [int]$y, [string]$texto) {
    $panel.Controls.Add((Reg (New-Texto $texto 0 $y 400 26 $fSub $cAcentoSuave) 'full'))
}

function Agregar-Nota($panel, [int]$y, [string]$texto, [int]$alto = 40) {
    if ($script:Flujo[$panel]) { $celdaN = Grid-Celda $panel $true $alto; $y = $celdaN.Y }
    $panel.Controls.Add((Reg (New-Texto $texto 0 $y 400 $alto $fDesc $cTexto2) 'full'))
}

# Fila: botón a la izquierda y explicación a la derecha
function Agregar-Fila($panel, [int]$y, [string]$texto, [string]$desc, [scriptblock]$tarea = $null) {
    $f = $script:Flujo[$panel]
    if ($f) {
        # ---- Tarjeta de acción estilo grilla (2 columnas, con ícono) ----
        $celda = Grid-Celda $panel $false 104
        $card = New-Tarjeta-Mod $panel $celda.Y 104 $celda.Modo
        $card.Tag = $f.Icono
        $card.Add_Paint({
            param($s, $e)
            $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
            $bx = 14; $by = 14; $bs = 34
            $rc = Ruta-Redonda $bx $by $bs $bs 10
            $g.FillPath((Pincel ([System.Drawing.Color]::FromArgb(40, $cAcento))), $rc)
            $lp = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(90, $cAcentoSuave), 1); $g.DrawPath($lp, $rc); $lp.Dispose(); $rc.Dispose()
            $bmp = Icono ([string]$s.Tag) $cAcentoSuave 20
            if ($bmp) { $g.DrawImage($bmp, ($bx + 7), ($by + 7), 20, 20) }
        })
        $b = New-Boton $texto 220 34
        $b.Location = New-Object System.Drawing.Point(58, 14)
        if ($tarea) {
            $b.Tag = $tarea
            $b.Add_Click({ $null = Iniciar-Tarea $this.Tag })
        }
        $card.Controls.Add((Reg $b 'full' 0 -1 16))
        $l = New-Texto $desc 16 60 260 34 $fChica $cTexto2
        $card.Controls.Add((Reg $l 'full' 0 -1 16))
        return $b
    }
    $card = New-Tarjeta $panel $y 84
    $b = New-Boton $texto 250 36
    $b.Location = New-Object System.Drawing.Point(10, 9)
    if ($tarea) {
        $b.Tag = $tarea
        $b.Add_Click({ $null = Iniciar-Tarea $this.Tag })
    }
    $card.Controls.Add($b)
    $l = New-Texto $desc 14 48 300 30 $fChica $cTexto2
    $card.Controls.Add((Reg $l 'full' 0 -1 14))
    return $b
}

# Fila con interruptor: muestra si está activado y se prende o apaga con un clic
$script:Inter = @{}
$InfoOpciones = @{
    liviano = @{ P = 'Es un atajo: prende juntas 4 opciones de esta pestaña (Máximo rendimiento, Efectos visuales al mínimo, Sin transparencias y Apps en segundo plano apagadas).'; G = 'La PC más ágil con un solo clic. Sirve mucho en PCs con pocos recursos.'; R = 'Lo mismo que cada una de esas 4 opciones: Windows se ve más simple y gasta un poco más de luz. Al apagarlo vuelve todo como estaba.' }
    energia = @{ P = 'Windows viene en "Equilibrado": baja la velocidad del procesador cuando no hace falta, para ahorrar luz y que la PC caliente menos (en notebooks, para que dure la batería).'; G = 'El procesador queda siempre listo a toda velocidad: responde más rápido y hay menos tirones al arrancar algo pesado.'; R = 'Gasta más luz, la PC calienta un poco más y los ventiladores pueden sonar más. En notebook la batería dura menos.' }
    visual = @{ P = 'Las animaciones, sombras y efectos están para que Windows se vea lindo y moderno.'; G = 'Menos trabajo para la placa de video y el procesador: las ventanas se abren al instante, sobre todo en PCs viejas.'; R = 'Windows se ve más simple, sin sombras ni animaciones suaves, y las letras pueden verse un poco menos suaves. No se rompe nada.' }
    transp = @{ P = 'El efecto de vidrio de la barra de tareas y los menús es solo estético.'; G = 'Un poco menos de trabajo para la placa de video.'; R = 'La barra de tareas y los menús se ven de un color liso. Nada más.' }
    fondoapps = @{ P = 'Las apps de la tienda de Windows (Correo, Clima, Fotos, etc.) siguen activas por atrás para actualizarse y mandarte avisos.'; G = 'Menos memoria, procesador e internet usados por atrás.'; R = 'Esas apps pueden dejar de avisarte al instante (por ejemplo, mails nuevos en la app Correo). Los programas comunes como Chrome, Discord o Steam no se ven afectados.' }
    inicio = @{ P = '"Inicio rápido" guarda parte de Windows al apagar para prender más rápido. Algunas PCs lo traen apagado.'; G = 'La PC prende más rápido.'; R = 'Al apagar no se limpia del todo la memoria (reiniciar sí la limpia). En casos raros da problemas si tenés dos sistemas instalados o con algún driver. Si notás algo raro, usá "Reiniciar".' }
    respuesta = @{ P = 'Windows reparte el procesador de forma pareja entre todo lo que está abierto.'; G = 'El programa o juego que tenés adelante recibe más tiempo del procesador: se siente más ágil.'; R = 'Lo que corre por atrás (descargas, conversiones de video) puede ir un poco más lento.' }
    nucleos = @{ P = 'Windows "duerme" los núcleos del procesador que no se están usando, para ahorrar energía y calor.'; G = 'Todos los núcleos están listos al instante: menos demora cuando de golpe hace falta potencia (juegos, abrir programas).'; R = 'Más consumo de luz y algo más de temperatura. En notebook la batería dura menos.' }
    throttling = @{ P = 'Windows le baja la potencia a los programas que están en segundo plano para ahorrar energía. Está pensado para notebooks.'; G = 'Lo que corre por atrás (Discord, música, grabación, descargas) no se frena.'; R = 'Más consumo de energía, sobre todo en notebook.' }
    menus = @{ P = 'Windows espera un instante antes de abrir los menús, para que no se abran por accidente al pasar el mouse.'; G = 'Todo se siente más rápido al usar menús.'; R = 'Algún menú puede abrirse sin querer al pasar el mouse por encima.' }
    arranqueapps = @{ P = 'Windows demora a propósito los programas de inicio unos segundos, para que el escritorio aparezca primero.'; G = 'Los programas que arrancan con Windows se abren apenas entrás.'; R = 'Si tenés muchos programas de inicio, los primeros segundos pueden sentirse cargados.' }
    cierre = @{ P = 'Al apagar, Windows espera unos segundos a que cada programa se cierre bien, para que no pierdas cosas sin guardar.'; G = 'La PC se apaga y reinicia más rápido, y los programas trabados se cierran antes.'; R = 'Si dejaste algo sin guardar, Windows espera menos antes de cerrarlo. Guardá antes de apagar.' }
    gamemode = @{ P = 'Viene prendido en la mayoría de las PCs. Si está apagado, Windows trata al juego igual que a cualquier programa.'; G = 'El juego tiene prioridad y Windows no instala actualizaciones mientras jugás.'; R = 'En casos raros algún juego o programa de grabación anda peor. Si lo notás, apagalo.' }
    dvr = @{ P = 'Windows graba por atrás los últimos minutos del juego para que puedas guardar un clip cuando quieras (Xbox Game Bar).'; G = 'Más FPS y menos uso de la placa de video y del disco.'; R = 'No vas a poder guardar clips de "lo que acaba de pasar" con Windows. Las capturas manuales y programas como OBS o NVIDIA siguen andando.' }
    mouse = @{ P = 'La "precisión del puntero" hace que el mouse llegue más lejos si lo movés rápido. Ayuda en escritorios grandes o con mouses chicos.'; G = 'Cada movimiento lleva el puntero siempre a la misma distancia: apuntás mejor en los juegos.'; R = 'Al principio el mouse se siente distinto. Quizás tengas que ajustar la sensibilidad.' }
    hags = @{ P = 'Viene apagado para no tener problemas con placas de video y drivers viejos.'; G = 'La placa de video organiza su propio trabajo: menos demora y a veces más FPS en placas modernas (NVIDIA serie 10 o más nueva, AMD serie 5000 o más nueva).'; R = 'En placas viejas o con drivers raros puede dar tirones o pantallas negras. Se apaga igual que se prende. Necesita reiniciar.' }
    ventana = @{ P = 'Viene apagado para no cambiar cómo funcionan los juegos viejos.'; G = 'Los juegos en ventana o "sin bordes" usan un modo más moderno: menos demora y más FPS.'; R = 'Algún juego viejo puede verse raro o parpadear. Al apagarlo vuelve como estaba.' }
    pantallacompleta = @{ P = 'Windows mezcla el juego con el escritorio para que puedas cambiar de ventana rápido.'; G = 'El juego toma el control total de la pantalla: menos retraso de imagen.'; R = 'Cambiar de ventana con Alt+Tab puede tardar más o la pantalla puede parpadear un instante.' }
    vbs = @{ P = 'El "aislamiento del núcleo" es una protección de Windows que encierra las partes más sensibles del sistema para que un virus no pueda meterse ahí.'; G = 'Puede dar entre un 5% y un 15% más de FPS en muchos juegos.'; R = 'La PC queda menos protegida contra ataques avanzados. Algunos juegos con antitrampas (por ejemplo Valorant) o programas de trabajo pueden pedir que esté prendido. Necesita reiniciar.' }
    mmcss = @{ P = 'Windows reserva parte del procesador para tareas de fondo y le da prioridad media a los juegos.'; G = 'El juego recibe más procesador y más prioridad en la placa de video: menos tirones.'; R = 'Lo que corre por atrás (música, transmisiones, descargas) puede ir más lento mientras jugás.' }
    red = @{ P = 'Windows frena un poco internet cuando hay juegos o música, para que el sonido no se corte en PCs lentas.'; G = 'La conexión no se frena mientras jugás o ves videos.'; R = 'En PCs muy viejas, el sonido podría cortarse a veces cuando se usa mucho internet.' }
    nagle = @{ P = 'Windows junta los datos chiquitos antes de mandarlos por internet, para ahorrar conexión. Sirve para descargas, no para juegos.'; G = 'Los datos del juego salen al instante: menos lag en juegos online.'; R = 'Se usa un poquito más de internet, casi no se nota. Necesita reiniciar.' }
    timer = @{ P = 'Windows deja que cada programa cambie la precisión de su reloj interno por su cuenta, para ahorrar energía.'; G = 'Los tiempos del sistema son más exactos: los frames salen más parejos y hay menos tirones.'; R = 'Un poco más de consumo de energía. Necesita reiniciar.' }
    usb = @{ P = 'Windows "duerme" los aparatos USB que no se usan por un rato, para ahorrar energía. Está pensado para notebooks.'; G = 'El mouse, el teclado y el joystick nunca se duermen: no hay retraso al volver a usarlos.'; R = 'Un poquito más de consumo. En notebook la batería dura algo menos. Necesita reiniciar.' }
    redahorro = @{ P = 'Windows puede apagar la placa de red para ahorrar energía cuando la PC está quieta.'; G = 'La conexión siempre está despierta: ping más estable y sin cortes al volver a usar la PC.'; R = 'Un poco más de consumo. Necesita reiniciar.' }
    entrega = @{ P = 'Windows comparte pedazos de sus actualizaciones con otras PCs (de tu casa o de internet) para que las bajen más rápido.'; G = 'Tu internet no se usa para subirles actualizaciones a otros: más velocidad libre y mejor ping.'; R = 'Si tenés varias PCs en tu casa, cada una baja sus actualizaciones por separado (usa un poco más de datos).' }
    clip = @{ P = 'Viene apagado: Windows solo recuerda lo último que copiaste.'; G = 'Con Windows + V ves todo lo que copiaste y elegís qué pegar.'; R = 'Lo que copiás, incluidas contraseñas, queda en la lista hasta que reinicies o lo borres.' }
    toast = @{ P = 'Windows muestra avisos de mails, actualizaciones y apps para que no te pierdas nada.'; G = 'Nada te interrumpe mientras trabajás o jugás.'; R = 'Podés perderte avisos importantes en el momento. Igual quedan guardados en el centro de notificaciones.' }
    telemetria = @{ P = 'Windows le manda a Microsoft datos de cómo usás la PC y de los errores, para mejorar el sistema.'; G = 'Más privacidad y un poco menos de trabajo e internet por atrás.'; R = 'Microsoft recibe menos información para arreglar errores y se pierden algunas recomendaciones personalizadas.' }
    anuncios = @{ P = 'Windows te asigna un código de publicidad para que las apps te muestren anuncios según lo que hacés.'; G = 'Más privacidad: los anuncios dejan de ser personalizados.'; R = 'Ninguno. Vas a seguir viendo anuncios, pero genéricos.' }
    sugerencias = @{ P = 'Windows muestra recomendaciones, consejos y apps sugeridas, y a veces instala algunas solas (juegos o apps promocionadas).'; G = 'Menú Inicio más limpio y sin apps que aparecen solas.'; R = 'Te perdés los consejos de Windows. Nada importante.' }
    actividad = @{ P = 'Windows guarda lo que hacés (archivos, páginas) para mostrarte un historial y que sigas en otro dispositivo.'; G = 'Más privacidad y menos trabajo por atrás.'; R = 'No vas a ver tu historial de actividad en Windows.' }
    busquedaweb = @{ P = 'El buscador del menú Inicio también busca en internet (Bing) lo que escribís.'; G = 'Las búsquedas son más rápidas, solo en tu PC, y lo que escribís no sale a internet.'; R = 'Ya no aparecen resultados de internet en el menú Inicio.' }
    edge = @{ P = 'Edge se carga solo al prender la PC y se queda abierto por atrás aunque lo cierres, para abrir más rápido y seguir mandando avisos.'; G = 'Libera memoria y hace que la PC termine de prender antes, sobre todo si no usás Edge.'; R = 'Edge tarda un segundo más en abrir la primera vez. Si usás avisos de páginas en Edge, solo te llegan con Edge abierto.' }
    widgets = @{ P = 'Windows trae widgets (noticias, clima, bolsa) y Copilot (su asistente con inteligencia artificial) para tener todo a mano. Se cargan por atrás y usan internet.'; G = 'Se apagan por completo (no solo los íconos): menos memoria y procesador usados por atrás, y la barra de tareas más limpia.'; R = 'No vas a tener el panel de noticias y clima ni Copilot. Se vuelven a activar apagando esta opción. Se nota del todo al reiniciar.' }
    autolimpieza = @{ P = 'Viene apagada: los archivos temporales se juntan hasta que los borrás vos.'; G = 'Todos los domingos se borran solos y el disco no se llena de basura.'; R = 'Ninguno: son archivos que Windows vuelve a crear si los necesita. Algún programa puede tardar un poco más la primera vez después.' }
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

# ==========================================================
#   Modo GRILLA: tarjetas en 2 columnas (estilo Paragon)
# ==========================================================
$script:Flujo = @{}
$script:GridIcono = 'config'
function Grid-On($panel, [int]$inicio = 0, [int]$paso = 164) {
    $script:Flujo[$panel] = @{ Col = 0; Row = 0; Y0 = $inicio; Paso = $paso; Icono = $script:GridIcono }
}
# Reserva una celda en la grilla del panel. Devuelve @{ Modo; Y }.
function Grid-Celda($panel, [bool]$completa = $false, [int]$alto = 104) {
    $f = $script:Flujo[$panel]
    if (-not $f) { return $null }
    if ($completa) {
        if ($f.Col -ne 0) { $f.Col = 0; $f.Row++ }
        $y = $f.Y0 + $f.Row * $f.Paso
        $filas = [int][Math]::Ceiling(($alto + 12) / $f.Paso); if ($filas -lt 1) { $filas = 1 }
        $f.Row += $filas
        return @{ Modo = 'full'; Y = $y }
    }
    $modo = if ($f.Col -eq 0) { 'h0' } else { 'h1' }
    $y = $f.Y0 + $f.Row * $f.Paso
    $f.Col++; if ($f.Col -ge 2) { $f.Col = 0; $f.Row++ }
    return @{ Modo = $modo; Y = $y }
}
# Tarjeta con modo de ancho ('full','h0','h1')
function New-Tarjeta-Mod($padre, [int]$y, [int]$h, [string]$modo) {
    $c = New-Object System.Windows.Forms.Panel
    Doble-Buffer $c
    $c.BackColor = $cPanel
    $c.Location = New-Object System.Drawing.Point(0, $y)
    $c.Size = New-Object System.Drawing.Size(300, $h)
    $c.Add_Paint({ param($s, $e) Pintar-Tarjeta $s $e.Graphics })
    $c.Add_Resize({ $this.Invalidate() })
    $padre.Controls.Add((Reg $c $modo))
    [void]$script:TarjetasBrillo.Add($c)
    return $c
}

function Agregar-Interruptor($panel, [int]$y, [string]$clave, [string]$titulo, [string]$desc, [scriptblock]$alActivar, [scriptblock]$alDesactivar) {
    $f = $script:Flujo[$panel]
    if ($f) {
        # ---- Tarjeta estilo grilla (2 columnas, alta, con ícono) ----
        $celda = Grid-Celda $panel $false 150
        $card = New-Tarjeta-Mod $panel $celda.Y 150 $celda.Modo
        $card.Cursor = [System.Windows.Forms.Cursors]::Hand
        $t = New-Texto $titulo 60 14 200 40 $fNegrita $cTexto
        $card.Controls.Add((Reg $t 'full' 0 -1 16))
        $d = New-Texto $desc 16 58 260 30 $fChica $cTexto2
        $card.Controls.Add((Reg $d 'full' 0 -1 16))
        # Estado anclado al piso real de la tarjeta (siempre a 12px del borde de abajo)
        $est = New-Texto 'Revisando...' 16 0 160 28 $fNegrita $cTexto2
        $est.TextAlign = 'MiddleLeft'
        $card.Controls.Add((Reg $est 'full' 40 -1 86))
        $card.Add_Paint({
            param($s, $e)
            $it = $script:Inter[[string]$s.Tag]; if (-not $it) { return }
            $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
            # caja de ícono arriba-izquierda
            $bx = 14; $by = 14; $bs = 36
            $rc = Ruta-Redonda $bx $by $bs $bs 10
            $g.FillPath((Pincel ([System.Drawing.Color]::FromArgb(40, $cAcento))), $rc)
            $lp = New-Object System.Drawing.Pen([System.Drawing.Color]::FromArgb(90, $cAcentoSuave), 1); $g.DrawPath($lp, $rc); $lp.Dispose(); $rc.Dispose()
            $bmp = Icono $it.Icono $cAcentoSuave 20
            if ($bmp) { $g.DrawImage($bmp, ($bx + 8), ($by + 8), 20, 20) }
            # interruptor abajo-derecha (fila propia, con margen del piso)
            $sw2 = 50; $sh = 28; $sx = $s.Width - 16 - $sw2; $sy = $s.Height - 40
            $col = $cBorde; if ($it.On -eq $true) { $col = $cAcento }
            $ruta = Ruta-Redonda $sx $sy $sw2 $sh 14; Pintar-Metal $g $ruta $sy $sh $col 18; $ruta.Dispose()
            $kx = $sx + 4; if ($it.On -eq $true) { $kx = $sx + $sw2 - 25 }
            $per = Ruta-Redonda $kx ($sy + 4) 20 20 10; Pintar-Metal $g $per ($sy + 4) 20 (Color '#e9ecf2') 10; $per.Dispose()
        })
        $script:Inter[$clave] = @{ Sw = $card; Est = $est; On = $null; Si = $alActivar; No = $alDesactivar; Titulo = $titulo; Grid = $true; Icono = $f.Icono }
        foreach ($ctl in @($card, $t, $d, $est)) {
            $ctl.Tag = $clave
            $ctl.Cursor = [System.Windows.Forms.Cursors]::Hand
            $ctl.Add_Click({
                $it = $script:Inter[$this.Tag]
                $script:ToggleClic = @{ K = $this.Tag; On = ($it.On -ne $true); T = [DateTime]::Now.AddMilliseconds(-50) }
                if ($it.On -eq $true) { & $it.No $this.Tag } else { & $it.Si $this.Tag }
            })
        }
        return
    }
    # ---- Tarjeta clásica (una por fila) ----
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
    # El interruptor se dibuja DENTRO de la tarjeta (sin panel aparte), así no queda ningún cuadrado de fondo detrás
    $card.Add_Paint({
        param($s, $e)
        $it = $script:Inter[[string]$s.Tag]; if (-not $it) { return }
        $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
        $sw2 = 54; $sh = 30
        $sx = $s.Width - 14 - $sw2; $sy = [int](($s.Height - $sh) / 2)
        $col = $cBorde; if ($it.On -eq $true) { $col = $cAcento }
        $ruta = Ruta-Redonda $sx $sy $sw2 $sh 15
        Pintar-Metal $g $ruta $sy $sh $col 18
        $ruta.Dispose()
        $kx = $sx + 4; if ($it.On -eq $true) { $kx = $sx + $sw2 - 27 }
        $perilla = Ruta-Redonda $kx ($sy + 4) 21 21 10.5
        Pintar-Metal $g $perilla ($sy + 4) 21 (Color '#e9ecf2') 10
        $perilla.Dispose()
    })
    $script:Inter[$clave] = @{ Sw = $card; Est = $est; On = $null; Si = $alActivar; No = $alDesactivar; Titulo = $titulo }
    foreach ($ctl in @($card, $t, $d, $est)) {
        $ctl.Tag = $clave
        $ctl.Cursor = [System.Windows.Forms.Cursors]::Hand
        $ctl.Add_Click({
            $it = $script:Inter[$this.Tag]
            $script:ToggleClic = @{ K = $this.Tag; On = ($it.On -ne $true); T = [DateTime]::Now.AddMilliseconds(-50) }
            if ($it.On -eq $true) { & $it.No $this.Tag } else { & $it.Si $this.Tag }
        })
    }
}
function Poner-Interruptor([string]$clave, $on) {
    if (-not $script:Inter.ContainsKey($clave)) { return }
    $it = $script:Inter[$clave]
    $it.On = $on
    if ($on -eq $true) { $it.Est.Text = 'Activado'; $it.Est.ForeColor = $cVerde }
    elseif ($on -eq $false) { $it.Est.Text = 'Desactivado'; $it.Est.ForeColor = $cTexto2 }
    else { $it.Est.Text = 'Revisando...'; $it.Est.ForeColor = $cTexto2 }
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


# Interruptor que prende o apaga un ajuste de Windows
$SiAjuste = { param($k) $null = Iniciar-Tarea $tToggle @{ K = $k; On = $true } }
$NoAjuste = { param($k) $null = Iniciar-Tarea $tToggle @{ K = $k; On = $false } }
function Inter-Ajuste($sub, [int]$y, [string]$k, [string]$titulo, [string]$desc) { Agregar-Interruptor $sub $y $k $titulo $desc $SiAjuste $NoAjuste }

# Fila para ELEGIR una opción (un solo valor con varias alternativas, estilo segmentos)
$script:OpcionesWin = @()
function Opcion-Reg($panel, [int]$y, [string]$titulo, [string]$desc, [string]$path, [string]$name, [string]$tipo, $ops, [bool]$reinicio = $false) {
    if ($script:Flujo[$panel]) { $celdaO = Grid-Celda $panel $true 92; $card = New-Tarjeta-Mod $panel $celdaO.Y 92 'full' }
    else { $card = New-Tarjeta $panel $y 86 }
    $t = New-Texto $titulo 16 8 300 22 $fNegrita $cTexto
    $card.Controls.Add((Reg $t 'full' 0 -1 12))
    $dd = New-Texto $desc 16 30 300 20 $fChica $cTexto2
    $dd.AutoEllipsis = $true
    $card.Controls.Add((Reg $dd 'full' 0 -1 12))
    $opsSeg = @(); foreach ($o in $ops) { $opsSeg += , @{ Texto = $o.T; Valor = [string]$o.V } }
    $dato = @{ Path = $path; Name = $name; Tipo = $tipo; Reinicio = $reinicio }
    $seg = New-Segmentos $card 16 52 $opsSeg { param($v, $d) $null = Iniciar-Tarea $tOpcionReg @{ Path = $d.Path; Name = $d.Name; Tipo = $d.Tipo; Val = [int]$v; Reinicio = $d.Reinicio } } 32 $dato
    $script:OpcionesWin += , @{ Seg = $seg; Path = $path; Name = $name }
}
function Marcar-Opciones {
    foreach ($o in $script:OpcionesWin) {
        $v = Leer-Reg $o.Path $o.Name
        if ($null -ne $v) { Segmentos-Marcar $o.Seg ([string][int]$v) } else { Segmentos-Marcar $o.Seg '' }
    }
}

# ==========================================================
#   SECCIÓN: Inicio
# ==========================================================

# ==========================================================
#   Pantalla de Inicio (tablero con el estado del equipo)
# ==========================================================
function New-Donut([string]$tit, $col) {
    $p = New-Object System.Windows.Forms.Panel
    $p.BackColor = $cPanel
    $p.Tag = @{ Pct = 0; Col = $col; Tit = $tit; Val = '-'; Sub = ''; Goto = $null; Hint = '' }
    Doble-Buffer $p
    $p.Cursor = [System.Windows.Forms.Cursors]::Hand
    $p.Add_Click({ $gt = $this.Tag.Goto; if ($gt) { Ir-A $gt.Sec $gt.Tab $gt.Metric } })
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
            $fv = $fNegrita
            if ([System.Windows.Forms.TextRenderer]::MeasureText([string]$t.Val, $fNegrita).Width -gt ($s.Width - $tx - 10)) { $fv = $fDesc }   # si no entra, letra un poco más chica
            [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$t.Val, $fv, (New-Object System.Drawing.Rectangle($tx, ($by + 24), ($s.Width - $tx - 10), 22)), $cTexto, [System.Windows.Forms.TextFormatFlags]'NoPrefix, EndEllipsis, VerticalCenter')
            [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$t.Sub, $fChica, (New-Object System.Drawing.Point($tx, ($by + 46))), $cTexto2, [System.Windows.Forms.TextFormatFlags]'NoPrefix')
            if ($t.Hint) {
                $hs = [System.Windows.Forms.TextRenderer]::MeasureText([string]$t.Hint, $fChica)
                [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$t.Hint, $fChica, (New-Object System.Drawing.Rectangle(($s.Width - $hs.Width - 16), ($s.Height - 24), ($hs.Width + 6), 18)), $cAcentoSuave, [System.Windows.Forms.TextFormatFlags]'NoPrefix, Right')
            }
        } catch {}
    })
    return $p
}

# Mini gráfico en vivo (compacto) para mostrar un recurso dentro de su sección
function New-MiniGauge($tit, $col) {
    $p = New-Object System.Windows.Forms.Panel
    $p.BackColor = $cPanel
    $p.Size = New-Object System.Drawing.Size(232, 58)
    $p.Tag = @{ Pct = 0; Col = $col; Tit = $tit; Val = '-' }
    Doble-Buffer $p
    $p.Add_Paint({
        param($s, $e)
        try {
            $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
            Pintar-Tarjeta $s $g
            $t = $s.Tag
            $d = 40; $bx = 12; $by = [int](($s.Height - $d) / 2); $gr = 6
            $pb = New-Object System.Drawing.Pen($cPanel2, $gr); $g.DrawEllipse($pb, ($bx + $gr / 2), ($by + $gr / 2), ($d - $gr), ($d - $gr)); $pb.Dispose()
            $pct = [Math]::Max(0, [Math]::Min(100, [int]$t.Pct))
            if ($pct -gt 0) { $pf = New-Object System.Drawing.Pen($t.Col, $gr); $pf.StartCap = 'Round'; $pf.EndCap = 'Round'; $g.DrawArc($pf, ($bx + $gr / 2), ($by + $gr / 2), ($d - $gr), ($d - $gr), -90, (360.0 * $pct / 100.0)); $pf.Dispose() }
            [System.Windows.Forms.TextRenderer]::DrawText($g, ([string]$pct + '%'), $fChica, (New-Object System.Drawing.Rectangle($bx, $by, $d, $d)), $cTexto, [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, NoPrefix')
            $tx = $bx + $d + 10
            [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$t.Tit, $fChica, (New-Object System.Drawing.Point($tx, ($by + 2))), (Aclarar $cTexto2 -20), [System.Windows.Forms.TextFormatFlags]'NoPrefix')
            [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$t.Val, $fNegrita, (New-Object System.Drawing.Rectangle($tx, ($by + 20), ($s.Width - $tx - 8), 20)), $cTexto, [System.Windows.Forms.TextFormatFlags]'NoPrefix, EndEllipsis, VerticalCenter')
        } catch {}
    })
    return $p
}

$secInicio = New-Object System.Windows.Forms.Panel
$secInicio.Dock = 'Fill'
$secInicio.BackColor = $cFondo
$secInicio.Visible = $false
Doble-Buffer $secInicio
$secInicio.Add_Paint({
    param($s, $e)
    Pintar-Manchas $e.Graphics $s.Width $s.Height
})
[void]$script:PanelesBlob.Add($secInicio)
$secInicio.Add_Resize({ $this.Invalidate(); foreach ($hijo in $this.Controls) { $hijo.Invalidate() } })
$secInicio.Visible = $true
$script:secDash = $secInicio

$lblSaludo = New-Texto 'Hola' 28 16 600 38 $fTitulo $cTexto
$secInicio.Controls.Add($lblSaludo)
$lblSaludoSub = New-Texto '' 28 56 700 22 $fDesc $cTexto2
$secInicio.Controls.Add($lblSaludoSub)

$script:donCpu = New-Donut 'PROCESADOR' $cVerde
$script:donMem = New-Donut 'MEMORIA' $cViol
$script:donDisco = New-Donut 'DISCO' $cAmarillo
# Cada gráfico lleva a la sección para liberar ese recurso
$script:donCpu.Tag.Goto = @{ Sec = 'Rendimiento'; Tab = 'Abierto ahora'; Metric = 'cpu' }; $script:donCpu.Tag.Hint = 'Ver apps  →'
$script:donMem.Tag.Goto = @{ Sec = 'Rendimiento'; Tab = 'Abierto ahora'; Metric = 'ram' }; $script:donMem.Tag.Hint = 'Liberar  →'
$script:donDisco.Tag.Goto = @{ Sec = 'Limpieza'; Tab = 'Limpiar'; Metric = '' }; $script:donDisco.Tag.Hint = 'Liberar  →'
foreach ($dn in @($script:donCpu, $script:donMem, $script:donDisco)) { $secInicio.Controls.Add($dn) }

# Tarjeta "Tu equipo"
$cardEquipo = New-Object System.Windows.Forms.Panel
$cardEquipo.BackColor = $cPanel
Doble-Buffer $cardEquipo
$cardEquipo.Add_Paint({ param($s, $e) Pintar-Tarjeta $s $e.Graphics })
$secInicio.Controls.Add($cardEquipo)
$cardEquipo.Controls.Add((New-Texto 'Tu equipo' 18 14 300 24 $fSub $cTexto))
$script:specVal = @{}
$yy = 46
$script:specSep = @()
$script:specRows = @()
foreach ($kk in @('Procesador', 'Memoria', 'Placa de video', 'Sistema', 'Temperatura', 'Internet')) {
    $sep = New-Object System.Windows.Forms.Panel
    $sep.SetBounds(18, $yy, 100, 1); $sep.BackColor = (Aclarar $cPanel 14)
    $cardEquipo.Controls.Add($sep)
    $script:specSep += , $sep
    $lk = New-Texto $kk 18 ($yy + 8) 130 20 $fDesc $cTexto2
    $cardEquipo.Controls.Add($lk)
    $lv = New-Texto '-' 150 ($yy + 8) 150 20 $fDesc $cTexto
    $lv.TextAlign = 'MiddleRight'; $lv.AutoEllipsis = $true
    $cardEquipo.Controls.Add($lv)
    $script:specVal[$kk] = $lv
    $script:specRows += , @{ Sep = $sep; K = $lk; V = $lv }
    $yy += 34
}

# ==========================================================
#   Qué es y para qué sirve cada programa conocido
#   (texto corto que va debajo del nombre, y texto largo al pasar el mouse)
# ==========================================================
$InfoProc = @{
    'svchost' = @('Reúne los servicios internos de Windows', 'Windows junta acá muchos de sus servicios: internet, sonido, actualizaciones y más. Por eso suele figurar entre los que más memoria usan. Es normal y no se cierra.')
    'explorer' = @('El escritorio, la barra de tareas y las carpetas', 'Es lo que ves de Windows: el escritorio, la barra de tareas y las ventanas de carpetas. Si se cerrara, desaparecería todo eso.')
    'msmpeng' = @('El antivirus de Windows (Microsoft Defender)', 'Revisa archivos y programas para protegerte de virus. Puede usar más memoria y procesador mientras analiza la PC. Conviene dejarlo siempre abierto.')
    'mpdefendercoreservice' = @('Parte del antivirus de Windows', 'Ayuda a que Microsoft Defender, el antivirus de Windows, funcione bien. Conviene dejarlo.')
    'nissrv' = @('El antivirus de Windows en internet', 'Es la parte de Microsoft Defender que vigila la conexión a internet para frenar ataques.')
    'securityhealthservice' = @('El centro de seguridad de Windows', 'Controla que el antivirus y las protecciones de Windows estén funcionando y te avisa si algo falla.')
    'smartscreen' = @('Avisa si un archivo o programa es peligroso', 'Es la protección de Windows que revisa lo que descargás o abrís y te avisa si no es confiable.')
    'dwm' = @('Dibuja las ventanas de Windows', 'Arma la imagen que ves en la pantalla: ventanas, transparencias y animaciones. Usa más memoria con varias ventanas o monitores. No se puede cerrar.')
    'memory compression' = @('Windows achica memoria para ganar lugar', 'No es un programa: Windows achica lo que no estás usando para que la memoria rinda más. Es algo bueno.')
    'system' = @('El corazón de Windows', 'Maneja lo más básico de la PC: el disco, la memoria y los aparatos conectados. No se cierra.')
    'registry' = @('Guarda la configuración de Windows', 'Mantiene a mano los ajustes de Windows y de los programas para leerlos rápido.')
    'lsass' = @('Maneja tu usuario y tus contraseñas', 'Se ocupa del inicio de sesión y de la seguridad de Windows. No se cierra.')
    'csrss' = @('Pieza básica de Windows', 'Windows la necesita para funcionar. Si se cerrara, la PC se apagaría con un error.')
    'services' = @('Prende y apaga los servicios de Windows', 'Es el encargado de iniciar los servicios que trabajan por atrás. No se cierra.')
    'winlogon' = @('Inicio y cierre de sesión de Windows', 'Trabaja cuando entrás con tu usuario, bloqueás la PC o cerrás la sesión.')
    'searchindexer' = @('Prepara el buscador de Windows', 'Arma una lista de tus archivos para que el buscador los encuentre al instante. Trabaja más cuando agregaste muchos archivos.')
    'searchhost' = @('La ventana del buscador de Windows', 'Es lo que se abre cuando buscás algo desde la barra de tareas.')
    'startmenuexperiencehost' = @('El menú Inicio', 'Es el menú que se abre con el botón de Windows.')
    'shellexperiencehost' = @('Partes de la barra de tareas', 'Muestra paneles de Windows, como el reloj y los avisos.')
    'textinputhost' = @('Teclado en pantalla y emojis', 'Maneja el panel de emojis, el dictado y el teclado en pantalla de Windows.')
    'runtimebroker' = @('Controla los permisos de las apps', 'Vigila que las apps de la tienda de Windows usen solo lo que les permitiste, como la cámara o el micrófono.')
    'audiodg' = @('El sonido de Windows', 'Procesa el audio y sus efectos. Sin esto la PC se queda sin sonido.')
    'spoolsv' = @('Maneja la impresora', 'Pone en fila lo que mandás a imprimir.')
    'wmiprvse' = @('Da información de la PC a otros programas', 'Los programas le preguntan datos de la PC, como el uso del procesador. Este Optimizador también lo usa.')
    'dllhost' = @('Ayudante de Windows', 'Hace tareas por pedido de otros programas, como crear las miniaturas de fotos y videos.')
    'conhost' = @('Ayudante de las ventanas de comandos', 'Se abre junto con los programas que trabajan con ventana de comandos.')
    'taskhostw' = @('Hace tareas programadas de Windows', 'Ejecuta tareas de mantenimiento de Windows que corren por atrás.')
    'sihost' = @('Ayudante del escritorio', 'Maneja partes del escritorio, como los avisos y el menú Inicio.')
    'ctfmon' = @('Teclado e idiomas', 'Permite escribir en Windows y cambiar el idioma del teclado.')
    'applicationframehost' = @('Muestra las apps de la tienda de Windows', 'Es el marco de las ventanas de apps como Calculadora o Fotos.')
    'powershell' = @('El motor con el que anda el Optimizador', 'Es el motor de Windows con el que funciona este programa. Por eso no aparece la opción de cerrarlo.')
    'taskmgr' = @('El Administrador de tareas', 'Muestra lo que está abierto y cuánto consume. Se puede cerrar sin problema.')
    'widgets' = @('Noticias y clima de la barra de tareas', 'Es el panel de noticias, clima y bolsa de Windows. Lo podés apagar en Rendimiento > Ajustes.')
    'phoneexperiencehost' = @('Conecta tu celular con Windows', 'Es la app Enlace Móvil: muestra avisos, mensajes y fotos del celular. Si no la usás, se puede cerrar.')
    'onedrive' = @('Guarda tus archivos en la nube de Microsoft', 'Sube y sincroniza tus carpetas con OneDrive. Si lo cerrás, deja de sincronizar hasta que lo vuelvas a abrir.')
    'chrome' = @('Navegador de internet de Google', 'Cada pestaña y cada extensión usa su propia memoria. Cerrar pestañas que no usás es lo que más ayuda.')
    'msedge' = @('Navegador de internet de Microsoft', 'Puede quedar abierto por atrás aunque lo cierres. Eso se apaga en Rendimiento > Ajustes.')
    'msedgewebview2' = @('Muestra páginas dentro de otros programas', 'Lo usan otros programas para mostrar contenido de internet, por ejemplo Teams o los widgets. Si lo cerrás, puede fallar el programa que lo está usando.')
    'firefox' = @('Navegador de internet de Mozilla', 'Cada pestaña usa memoria. Cerrar las que no usás es lo que más ayuda.')
    'opera' = @('Navegador de internet Opera', 'Cada pestaña usa memoria. Cerrar las que no usás es lo que más ayuda.')
    'brave' = @('Navegador que bloquea anuncios', 'Cada pestaña usa memoria. Cerrar las que no usás es lo que más ayuda.')
    'discord' = @('Chat, llamadas y servidores', 'Sirve para hablar por voz, video o mensajes. Si lo cerrás, se corta la llamada y dejan de llegar los avisos.')
    'whatsapp' = @('Mensajes y llamadas de WhatsApp', 'Es WhatsApp en la PC. Si lo cerrás, los mensajes te siguen llegando al celular.')
    'telegram' = @('Mensajes de Telegram', 'Es Telegram en la PC. Si lo cerrás, los mensajes te siguen llegando al celular.')
    'ms-teams' = @('Reuniones y chat de trabajo de Microsoft', 'Sirve para videollamadas y mensajes de trabajo o estudio. Si lo cerrás, se corta la reunión.')
    'zoom' = @('Videollamadas', 'Si lo cerrás, se corta la reunión en la que estés.')
    'spotify' = @('Música y podcasts', 'Si lo cerrás, se corta la música.')
    'vlc' = @('Reproductor de videos y música', 'Si lo cerrás, se corta lo que estás viendo o escuchando.')
    'robloxplayerbeta' = @('El juego Roblox', 'Es Roblox abierto. Es normal que use mucha memoria mientras jugás. Si lo cerrás, salís de la partida.')
    'robloxstudiobeta' = @('Programa para crear juegos de Roblox', 'Guardá tu proyecto antes de cerrarlo.')
    'steam' = @('Tienda y biblioteca de juegos', 'Abre, descarga y actualiza tus juegos de Steam. No conviene cerrarlo mientras jugás a uno de sus juegos.')
    'steamwebhelper' = @('Muestra las ventanas de Steam', 'Dibuja la tienda, la biblioteca y el chat de Steam. Si lo cerrás, Steam lo suele volver a abrir. Para liberar esta memoria, cerrá Steam.')
    'epicgameslauncher' = @('Tienda y biblioteca de juegos de Epic', 'Abre y actualiza juegos como Fortnite. Suele poder cerrarse cuando el juego ya está abierto.')
    'epicwebhelper' = @('Muestra las ventanas de Epic Games', 'Dibuja la tienda y la biblioteca de Epic. Para liberar esta memoria, cerrá Epic Games.')
    'riotclientservices' = @('Abre los juegos de Riot', 'Lo necesitan League of Legends y Valorant para iniciar sesión y actualizarse.')
    'vgc' = @('Antitrampas de Valorant (Vanguard)', 'Controla que nadie haga trampa en los juegos de Riot. Si lo cerrás, esos juegos no abren hasta reiniciar la PC.')
    'battle.net' = @('Tienda y biblioteca de juegos de Blizzard', 'Abre y actualiza juegos como Overwatch, Diablo o Call of Duty.')
    'eadesktop' = @('Tienda y biblioteca de juegos de EA', 'Abre y actualiza juegos como EA FC, Battlefield o Los Sims.')
    'fortniteclient-win64-shipping' = @('El juego Fortnite', 'Si lo cerrás, salís de la partida.')
    'valorant-win64-shipping' = @('El juego Valorant', 'Si lo cerrás, salís de la partida.')
    'cs2' = @('El juego Counter-Strike 2', 'Si lo cerrás, salís de la partida.')
    'gta5' = @('El juego Grand Theft Auto V', 'Si lo cerrás, perdés lo que no se haya guardado.')
    'javaw' = @('Programa hecho con Java, como Minecraft', 'Java hace funcionar algunos programas y juegos. El más común es Minecraft. Guardá antes de cerrarlo.')
    'minecraft.windows' = @('El juego Minecraft', 'Es Minecraft para Windows. Salí del mundo antes de cerrarlo para que se guarde.')
    'gamebar' = @('La barra de juegos de Windows', 'Se abre con Windows + G y sirve para grabar y sacar capturas mientras jugás.')
    'nvcontainer' = @('Ayudante de la placa de video NVIDIA', 'Hace funcionar las opciones extra de NVIDIA, como grabar partidas y los ajustes de la placa.')
    'nvidia overlay' = @('Panel de NVIDIA dentro de los juegos', 'Sirve para grabar partidas y ver los FPS. Si no lo usás, se puede apagar desde la app de NVIDIA.')
    'radeonsoftware' = @('Ajustes de la placa de video AMD', 'Es el panel para configurar la placa de video y grabar partidas. La placa funciona igual si lo cerrás.')
    'obs64' = @('Graba la pantalla y transmite en vivo', 'Es OBS Studio. Si lo cerrás, se corta la grabación o la transmisión.')
    'wallpaper32' = @('Fondos de pantalla animados', 'Es Wallpaper Engine. Si lo cerrás, el fondo animado se va hasta que lo abras otra vez.')
    'wallpaper64' = @('Fondos de pantalla animados', 'Es Wallpaper Engine. Si lo cerrás, el fondo animado se va hasta que lo abras otra vez.')
    'claude' = @('Asistente con inteligencia artificial', 'Es la app de Claude para la PC. Si está haciendo una tarea, esperá a que termine antes de cerrarla.')
    'chatgpt' = @('Asistente con inteligencia artificial', 'Es la app de ChatGPT para la PC.')
    'code' = @('Editor para programar (Visual Studio Code)', 'Guardá tus archivos antes de cerrarlo.')
    'winword' = @('Documentos de Word', 'Guardá tus documentos antes de cerrarlo.')
    'excel' = @('Planillas de Excel', 'Guardá tus planillas antes de cerrarlo.')
    'powerpnt' = @('Presentaciones de PowerPoint', 'Guardá tus presentaciones antes de cerrarlo.')
    'outlook' = @('Correo y calendario de Microsoft', 'Si lo cerrás, dejan de llegar los avisos de mails nuevos.')
    'notion' = @('Notas y organización', 'Es la app de Notion para la PC.')
    'photoshop' = @('Editor de imágenes', 'Usa mucha memoria con imágenes grandes. Guardá tu trabajo antes de cerrarlo.')
    'illustrator' = @('Editor de dibujos y logos', 'Guardá tu trabajo antes de cerrarlo.')
    'googledrivefs' = @('Guarda tus archivos en la nube de Google', 'Sincroniza tus archivos con Google Drive. Si lo cerrás, deja de sincronizar hasta que lo vuelvas a abrir.')
    'dropbox' = @('Guarda tus archivos en la nube', 'Sincroniza tu carpeta de Dropbox. Si lo cerrás, deja de sincronizar hasta que lo vuelvas a abrir.')
    'qbittorrent' = @('Descargas por torrent', 'Si lo cerrás, se pausan las descargas.')
    'utorrent' = @('Descargas por torrent', 'Si lo cerrás, se pausan las descargas.')
    'anydesk' = @('Control de la PC a distancia', 'Permite manejar esta PC desde otra. Si no lo estás usando, conviene cerrarlo.')
    'optimizador' = @('Este programa', 'Es el Optimizador que estás usando ahora.')
}
# Devuelve @{ C = corto; L = largo } o $null si no se sabe qué es
function Info-Programa([string]$nombre, [string]$desc = '', [string]$ruta = '') {
    $i = $InfoProc[$nombre]
    if ($i) { return @{ C = $i[0]; L = $i[1] } }
    if ($ruta -match '\\steamapps\\common\\([^\\]+)\\') { return @{ C = ('Juego o programa de Steam: ' + $matches[1]); L = ('Está instalado desde Steam: ' + $matches[1] + '. Guardá antes de cerrarlo.') } }
    if ($desc -and $desc.Trim() -and $desc.Trim() -ne $nombre) { return @{ C = $desc.Trim(); L = ('Según el propio programa, es: ' + $desc.Trim() + '.') } }
    return $null
}

# Tarjeta "Lo que más consume ahora"
$cardConsume = New-Object System.Windows.Forms.Panel
$cardConsume.BackColor = $cPanel
Doble-Buffer $cardConsume
$cardConsume.Add_Paint({ param($s, $e) Pintar-Tarjeta $s $e.Graphics })
$secInicio.Controls.Add($cardConsume)
$cardConsume.Controls.Add((New-Texto 'Lo que más consume ahora' 18 14 360 24 $fSub $cTexto))
$cabMem = New-Texto 'MEMORIA' 18 40 90 16 $fChica $cTexto2
$cabMem.TextAlign = 'MiddleRight'
$cardConsume.Controls.Add($cabMem)
$notaConsume = New-Texto 'Liberar = sin cerrarlo  ·  Cerrar = guardá antes' 18 40 300 16 $fChica $cTexto2
$notaConsume.AutoEllipsis = $true
$cardConsume.Controls.Add($notaConsume)
$script:procRows = @()
$script:FilasCaben = 6
$yy = 62
for ($k = 0; $k -lt 6; $k++) {
    $row = New-Object System.Windows.Forms.Panel
    $row.SetBounds(16, $yy, 200, 32); $row.BackColor = $cPanel
    $ic = New-Object System.Windows.Forms.Panel
    $ic.SetBounds(2, 4, 24, 24); $ic.BackColor = $cPanel2
    Doble-Buffer $ic
    $ic.Add_Paint({ param($s, $e)
        $g = $e.Graphics; $g.SmoothingMode = 'AntiAlias'
        $r = Ruta-Redonda 0 0 23 23 6; $g.FillPath((Pincel $s.Tag.Col), $r); $r.Dispose()
        [System.Windows.Forms.TextRenderer]::DrawText($g, [string]$s.Tag.L, $fNegrita, (New-Object System.Drawing.Rectangle(0, 0, 24, 24)), (Texto-Sobre $s.Tag.Col), [System.Windows.Forms.TextFormatFlags]'HorizontalCenter, VerticalCenter, NoPrefix')
    })
    $ic.Tag = @{ Col = $cAcento; L = ''; K = $k }
    $row.Controls.Add($ic)
    # Nombre y, debajo, qué es (si no entra, termina en "...")
    $nm = New-Texto '' 36 2 200 19 $fDesc $cTexto
    $nm.TextAlign = 'MiddleLeft'; $nm.AutoEllipsis = $true
    $row.Controls.Add($nm)
    $de = New-Texto '' 36 21 200 17 $fChica $cTexto2
    $de.TextAlign = 'MiddleLeft'; $de.AutoEllipsis = $true
    $row.Controls.Add($de)
    # Al pasar el mouse: la explicación completa
    foreach ($c in @($ic, $nm, $de)) {
        if ($c -ne $ic) { $c.Tag = $k }
        $c.Add_MouseEnter({ $q = $this.Tag; if ($q -is [hashtable]) { $q = $q.K }; $f = $script:procRows[$q]; if ($f -and $f.Largo) { Mostrar-Cartel $f.Des $f.Largo } })
        $c.Add_MouseLeave({ $cartelDesc.Visible = $false })
    }
    $mm = New-Texto '' 0 6 80 20 $fDesc $cTexto2
    $mm.TextAlign = 'MiddleRight'
    $row.Controls.Add($mm)
    # Opciones de cada programa
    $bLib = New-Boton 'Liberar' 70 26
    $bLib.Font = $fChica
    $bLib.Tag = $k
    $bLib.Add_Click({ $it = $script:procRows[$this.Tag].Item; if ($it) { Liberar-Programa $it } })
    $row.Controls.Add($bLib)
    $bCer = New-Boton 'Cerrar' 66 26
    $bCer.Font = $fChica
    $bCer.Tag = $k
    $bCer.Add_Click({ $it = $script:procRows[$this.Tag].Item; if ($it) { Cerrar-Programa $it } })
    $row.Controls.Add($bCer)
    $sis = New-Texto 'Windows' 0 6 66 20 $fChica $cTexto2
    $sis.TextAlign = 'MiddleCenter'
    $row.Controls.Add($sis)
    $cardConsume.Controls.Add($row)
    $script:procRows += , @{ Row = $row; Ico = $ic; Nom = $nm; Des = $de; Largo = ''; Mem = $mm; Lib = $bLib; Cer = $bCer; Sis = $sis; Item = $null }
    $yy += 40
}

# Ubica cada fila según el ancho de la tarjeta
function Lay-Consume {
    $w = $cardConsume.ClientSize.Width
    $rw = $w - 32
    $angosta = $rw -lt 440   # ventana chica: solo "Cerrar", para que el nombre tenga lugar
    $cabMem.Left = $w - 18 - 90 - $(if ($angosta) { 74 } else { 146 })
    $notaConsume.Width = [Math]::Max(50, $cabMem.Left - 24)
    # si la ayuda no entra completa al lado de "MEMORIA", no se muestra (nunca cortada)
    $notaConsume.Visible = (-not $angosta) -and ([System.Windows.Forms.TextRenderer]::MeasureText($notaConsume.Text, $fChica).Width -le $notaConsume.Width)
    # Entran solo filas completas: se reparten el alto de la tarjeta (nunca una fila cortada)
    $libre = $cardConsume.ClientSize.Height - 60 - 8
    $script:FilasCaben = [int][Math]::Max(1, [Math]::Min($script:procRows.Count, [Math]::Floor($libre / 40)))
    $rh = [int][Math]::Max(40, [Math]::Min(50, [Math]::Floor($libre / $script:FilasCaben)))
    $m = [int](($rh - 40) / 2)
    for ($k = 0; $k -lt $script:procRows.Count; $k++) {
        $r = $script:procRows[$k]
        $r.Row.SetBounds(16, (60 + $k * $rh), $rw, $rh)
        $r.Row.Visible = ($null -ne $r.Item) -and ($k -lt $script:FilasCaben)
        $r.Ico.Top = $m + 8; $r.Nom.Top = $m + 2; $r.Des.Top = $m + 21; $r.Mem.Top = $m + 10
        $r.Cer.Location = New-Object System.Drawing.Point(($rw - 2 - 66), ($m + 7))
        $r.Sis.Location = New-Object System.Drawing.Point(($rw - 2 - 66), ($m + 10))
        $r.Lib.Location = New-Object System.Drawing.Point(($rw - 2 - 66 - 6 - 70), ($m + 7))
        $r.Lib.Visible = -not $angosta
        if ($angosta) { $r.Mem.Left = $r.Cer.Left - 8 - 80 } else { $r.Mem.Left = $r.Lib.Left - 8 - 80 }
        $r.Nom.Width = [Math]::Max(40, $r.Mem.Left - 36 - 6)
        $r.Des.Width = $r.Nom.Width
        if ($angosta) { $r.Mem.Top = $m + 1; $r.Des.Width = [Math]::Max(40, $r.Cer.Left - 36 - 6) }
    }
}

# Opciones: liberar memoria de un programa (sin cerrarlo) o cerrarlo
$tLiberarUno = {
    Log ''
    Paso ('Liberando memoria de ' + $Arg.N) 30
    if (-not ('MemAyuda' -as [type])) {
        Add-Type 'using System; using System.Runtime.InteropServices; public static class MemAyuda { [DllImport("psapi.dll")] public static extern bool EmptyWorkingSet(IntPtr h); }'
    }
    $antes = [double](Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory * 1KB
    foreach ($p in @(Get-Process -Name $Arg.N -ErrorAction SilentlyContinue)) { try { [void][MemAyuda]::EmptyWorkingSet($p.Handle) } catch {} }
    Start-Sleep -Milliseconds 800
    $despues = [double](Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory * 1KB
    $g = [Math]::Max(0, $despues - $antes)
    Log ('   ' + $Arg.N + ': se liberaron ' + (Tamano $g) + ' de memoria sin cerrarlo.')
    Paso ('Listo! ' + (Tamano $g) + ' liberados de ' + $Arg.N) 100
}
function Liberar-Programa($it) { $null = Iniciar-Tarea $tLiberarUno $it { Iniciar-Refresco } }
function Cerrar-Programa($it) {
    $script:CerrarUno = @(@{ N = $it.N; T = $it.N })
    Mostrar-Confirmacion ('¿Cerrar ' + $it.N + '?' + "`n`n" + 'Si tenés algo sin guardar ahí, se pierde. Guardalo antes.') 'Sí, cerrar' { $null = Iniciar-Tarea $tCerrarProcesos $script:CerrarUno { Iniciar-Refresco } }
}

function Saludo-Hora {
    $h = (Get-Date).Hour
    if ($h -lt 6) { return 'Buenas noches' }
    if ($h -lt 13) { return 'Buenos días' }
    if ($h -lt 20) { return 'Buenas tardes' }
    return 'Buenas noches'
}
$script:ColoresProc = @([System.Drawing.Color]::FromArgb(37, 99, 235), [System.Drawing.Color]::FromArgb(22, 163, 74), [System.Drawing.Color]::FromArgb(217, 70, 239), [System.Drawing.Color]::FromArgb(234, 88, 12), [System.Drawing.Color]::FromArgb(14, 165, 233), [System.Drawing.Color]::FromArgb(100, 116, 139))

function Lay-Inicio {
    $W = $secInicio.ClientSize.Width
    $H = $secInicio.ClientSize.Height
    if ($W -lt 60) { return }
    $pad = 28; $gap = 14
    $lblSaludo.Width = $W - 2 * $pad
    $lblSaludoSub.Width = $W - 2 * $pad
    # Ventana chica: todo un poco más junto, para que entren más filas
    $chica = $H -lt 460
    $y0 = 92; $dh = 104; $gv = 14; $fin = 16
    if ($chica) { $y0 = 88; $dh = 84; $gv = 10; $fin = 8 }
    $dw = [int](($W - 2 * $pad - 2 * $gap) / 3)
    $script:donCpu.SetBounds($pad, $y0, $dw, $dh)
    $script:donMem.SetBounds(($pad + $dw + $gap), $y0, $dw, $dh)
    $script:donDisco.SetBounds(($pad + 2 * ($dw + $gap)), $y0, ($W - 2 * $pad - 2 * ($dw + $gap)), $dh)
    $y1 = $y0 + $dh + $gv
    # La tarjeta ocupa lo que queda de ventana, y las filas se comprimen para entrar TODAS sin cortarse (sin barra)
    $nf = $script:specRows.Count
    $top0 = 44
    $ch = [Math]::Max(150, $H - $y1 - $fin)
    $cwL = [int](($W - 2 * $pad - $gap) * 0.45)
    $cwR = $W - 2 * $pad - $gap - $cwL
    $cardEquipo.SetBounds($pad, $y1, $cwL, $ch)
    $cardConsume.SetBounds(($pad + $cwL + $gap), $y1, $cwR, $ch)
    $paso = [Math]::Max(18, [Math]::Min(34, [int](($ch - $top0 - 10) / [Math]::Max(1, $nf))))
    $rh = [Math]::Max(16, [Math]::Min(20, $paso - 2))
    $koff = [Math]::Max(1, [int](($paso - $rh) / 2))
    for ($i = 0; $i -lt $nf; $i++) {
        $rw = $script:specRows[$i]; $ry = $top0 + $i * $paso
        $rw.Sep.SetBounds(18, $ry, ($cwL - 36), 1)
        $rw.K.SetBounds(18, ($ry + $koff), 130, $rh)
        $rw.V.SetBounds(150, ($ry + $koff), [Math]::Max(40, $cwL - 150 - 18), $rh)
    }
    Lay-Consume
}
$secInicio.Add_Resize({ Lay-Inicio })

function Llenar-Inicio($d) {
    if (-not $script:donCpu) { return }
    $lblSaludo.Text = Saludo-Hora
    $subt = ''
    if ($d.OSNAME) { $subt = [string]$d.OSNAME }
    if ($d.UP) { if ($subt) { $subt += '   -   ' }; $subt += 'encendida hace ' + (Formato-Duracion $d.UP) }
    $lblSaludoSub.Text = $subt
    if ($null -ne $d.CPU) {
        $script:donCpu.Tag.Pct = [int]$d.CPU
        $cn = ([string]$d.CPUNAME -replace '\s+with .*$', '' -replace '\s+\d+-Core Processor$', '' -replace '\(R\)|\(TM\)', '').Trim()
        $script:donCpu.Tag.Val = $cn
        if ($d.CORES) { $script:donCpu.Tag.Sub = [string]$d.CORES + ' núcleos' }
        $script:donCpu.Invalidate()
    }
    if ($d.MEMTOTAL) {
        $usado = $d.MEMTOTAL - $d.MEMLIBRE
        $script:donMem.Tag.Pct = [int](100 * $usado / $d.MEMTOTAL)
        $script:donMem.Tag.Val = (Tamano $usado) + ' de ' + (Tamano $d.MEMTOTAL)
        $script:donMem.Tag.Sub = (Tamano $d.MEMLIBRE) + ' libres'
        $script:donMem.Invalidate()
    }
    if ($d.DISCOT) {
        $usadoD = $d.DISCOT - $d.DISCO
        $script:donDisco.Tag.Pct = [int](100 * $usadoD / $d.DISCOT)
        $script:donDisco.Tag.Val = (Tamano $d.DISCO) + ' libres'
        $script:donDisco.Tag.Sub = 'de ' + (Tamano $d.DISCOT)
        $script:donDisco.Invalidate()
    }
    if ($d.CPUNAME) { $script:specVal['Procesador'].Text = ([string]$d.CPUNAME -replace '\(R\)|\(TM\)', '').Trim() }
    if ($d.MEMTOTAL) { $script:specVal['Memoria'].Text = [string][Math]::Round($d.MEMTOTAL / 1GB) + ' GB' }
    if ($d.GPUNAME) { $script:specVal['Placa de video'].Text = [string]$d.GPUNAME }
    if ($d.OSNAME) { $script:specVal['Sistema'].Text = [string]$d.OSNAME }
    if ($null -ne $d.TEMP) { $script:specVal['Temperatura'].Text = [string]$d.TEMP + ' °C' } else { $script:specVal['Temperatura'].Text = 'No disponible' }
    if ($null -ne $d.NETDOWN) { $script:specVal['Internet'].Text = [char]0x2193 + ' ' + (Tamano $d.NETDOWN) + '/s   ' + [char]0x2191 + ' ' + (Tamano $d.NETUP) + '/s' }
    if ($d.TOP) {
        $top = @($d.TOP)
        for ($k = 0; $k -lt $script:procRows.Count; $k++) {
            $r = $script:procRows[$k]
            if ($k -lt $top.Count) {
                $it = $top[$k]
                $nom = [string]$it.N
                $r.Nom.Text = $nom
                $inf = Info-Programa $nom ([string]$it.Desc) ([string]$it.Ruta)
                if ($inf) { $r.Des.Text = $inf.C; $r.Largo = $inf.L } else { $r.Des.Text = 'Sin información de este programa'; $r.Largo = '' }
                $r.Mem.Text = (Tamano ([double]$it.Mem))
                $ini = 'A'; if ($nom.Length -ge 1) { $ini = $nom.Substring(0, 1).ToUpper() }
                $r.Ico.Tag = @{ Col = $script:ColoresProc[$k % $script:ColoresProc.Count]; L = $ini; K = $k }
                $r.Ico.Invalidate()
                $r.Item = @{ N = $nom }
                $r.Row.Visible = ($k -lt $script:FilasCaben)
                # Los de Windows no se cierran (se puede romper algo): solo se les libera memoria
                $esSis = $nom -match ('^(' + $SistemaProc + ')$') -or $nom -match '^Optimizador'
                $r.Cer.Visible = -not $esSis; $r.Sis.Visible = $esSis
            } else { $r.Row.Visible = $false; $r.Item = $null }
        }
    }
}


$sInicio = Nueva-Seccion 'Inicio' 'Resumen' 'Optimizá la PC con un solo botón y mirá todo lo que cambiaste.'
$pestInicio = New-Pestanas $sInicio 70 @('Estado', 'Optimizar', 'Puntaje', 'Cambios activos', 'Historial')
$secInicio.Dock = 'Fill'
$pestInicio.Paneles['Estado'].Controls.Add($secInicio)
$sub = $pestInicio.Paneles['Optimizar']
$btnCompleta = New-Boton 'OPTIMIZAR TODO' 400 58 $true
$btnCompleta.Font = $fSub
$btnCompleta.Location = New-Object System.Drawing.Point(0, 0)
$sub.Controls.Add((Reg $btnCompleta 'full'))
Agregar-Nota $sub 64 'Crea un punto de restauración, borra temporales, pone máximo rendimiento y modo juego, mejora la conexión y optimiza el disco (a los SSD nunca los desfragmenta). Tarda unos minutos.'
$btnReiniciarPC = New-Boton 'Reiniciar la PC' 200 44
$btnReiniciarPC.Location = New-Object System.Drawing.Point(0, 112)
$sub.Controls.Add((Reg $btnReiniciarPC 'h0'))
$btnVolver = New-Boton 'Volver todo como estaba' 200 44
$btnVolver.Location = New-Object System.Drawing.Point(0, 112)
$sub.Controls.Add((Reg $btnVolver 'h1'))
$ayuda = New-Tarjeta $sub 176 160
$ayuda.Controls.Add((New-Texto '¿Primera vez? Así se usa:' 18 12 360 24 $fSub $cAcentoSuave))
$pasos = New-Texto ("1.  Tocá OPTIMIZAR TODO y esperá a que llegue al 100%.`n2.  Mirá ""Cambios activos"": ahí ves todo lo que se activó y lo podés deshacer.`n3.  Reiniciá la PC para que todo se note.`n4.  Recorrè el menú de arriba a la izquierda: cada opción dice qué hace.") 18 40 360 112 $fNormal $cTexto
$ayuda.Controls.Add((Reg $pasos 'full' 0 -1 12))

$sub = $pestInicio.Paneles['Cambios activos']
Agregar-Nota $sub 0 'Todo lo que cambiaste con el programa y sigue activo. Marcá lo que quieras deshacer, o apagalo en su sección.' 42
$listaCambios = New-ListaLinda $true 44 $fNormal 'No hay cambios activos: la PC está como estaba.'
$listaCambios.Location = New-Object System.Drawing.Point(0, 48)
$sub.Controls.Add((Reg $listaCambios 'full' 0 56))
$btnDeshacer = New-Boton 'Deshacer las marcadas' 200 44 $true
$sub.Controls.Add((Reg $btnDeshacer 'h0' 46))
$btnVolver2 = New-Boton 'Volver todo como estaba' 200 44
$sub.Controls.Add((Reg $btnVolver2 'h1' 46))

$sub = $pestInicio.Paneles['Historial']
$lblTotales = New-Texto 'Todavía no hay nada guardado.' 0 0 400 52 $fSub $cTexto
$sub.Controls.Add((Reg $lblTotales 'full'))
$listaHist = New-ListaLinda $false 40 $fNormal 'Cada vez que optimices o limpies, va a quedar anotado acá cuánto espacio liberaste.'
$listaHist.Location = New-Object System.Drawing.Point(0, 58)
$sub.Controls.Add((Reg $listaHist 'full' 0 0))

# ==========================================================
#   SECCIÓN: Velocidad
# ==========================================================
$sVel = Nueva-Seccion 'Rendimiento' 'Rendimiento' 'Que la PC abra, responda y funcione más rápido.'
$pestVel = New-Pestanas $sVel 70 @('Ajustes', 'Abierto ahora', 'Arranque', 'Servicios', 'Ajuste fino')
$sub = $pestVel.Paneles['Ajustes']
$script:GridIcono = 'rendimiento'; Grid-On $sub
Agregar-Interruptor $sub 0 'liviano' 'Modo liviano (todo junto)' 'Prende de una vez las 4 opciones de abajo. Apagarlo las apaga todas.' { param($k) $null = Iniciar-Tarea $tLiviano 'on' } { param($k) $null = Iniciar-Tarea $tLiviano 'off' }
Inter-Ajuste $sub 66 'energia' 'Máximo rendimiento' 'La PC usa toda su potencia todo el tiempo. Gasta un poco más.'
Inter-Ajuste $sub 132 'visual' 'Efectos visuales al mínimo' 'Saca sombras y animaciones de Windows. Se nota al reiniciar.'
Inter-Ajuste $sub 198 'transp' 'Sin transparencias' 'Menús sin efecto transparente: menos trabajo para la placa de video.'
Inter-Ajuste $sub 264 'fondoapps' 'Apps en segundo plano apagadas' 'Las apps de la tienda de Windows no trabajan cuando no las usás.'
Inter-Ajuste $sub 330 'inicio' 'Inicio rápido' 'La PC prende más rápido cuando la apagás y la volvés a prender.'
Inter-Ajuste $sub 462 'widgets' 'Sin widgets ni Copilot' 'Apaga del todo las noticias, el clima y Copilot de la barra de tareas.'
Inter-Ajuste $sub 396 'edge' 'Edge sin quedarse abierto por atrás' 'Edge deja de cargarse solo al prender la PC: libera memoria aunque no lo uses.'

$aProc = Armar-PestanaApps $pestVel.Paneles['Abierto ahora'] 'Lo que más memoria usa aparece arriba. Marcá lo que no estés usando y cerralo. Lo de "Sistema" es Windows funcionando y no se puede cerrar.' @(@{ Texto = 'Todo'; Valor = '' }, @{ Texto = 'Programas'; Valor = 'app' }, @{ Texto = 'Sistema'; Valor = 'sis' }) 'Cerrar marcados' 'Liberar memoria (sin cerrar nada)' 'Tocá "Actualizar lista" para ver qué está abierto.'
$aProc.Lista.Tag.Fila = 48   # lugar para el nombre y, debajo, qué es
$lblMemUso = New-Texto '' 316 48 300 36 $fNegrita $cTexto
$lblMemUso.TextAlign = 'MiddleLeft'
$pestVel.Paneles['Abierto ahora'].Controls.Add((Reg $lblMemUso 'full'))
$aArr = Armar-PestanaApps $pestVel.Paneles['Arranque'] 'Programas que se abren solos al prender la PC. Sacar los que no usás hace que prenda más rápido. No saques el antivirus, el audio ni la placa de video.' @(@{ Texto = 'Todos'; Valor = '' }, @{ Texto = 'Activos'; Valor = 'on' }, @{ Texto = 'Sacados'; Valor = 'off' }) 'Sacar del arranque' 'Volver a activar' 'Tocá "Actualizar lista" para ver qué arranca con Windows.'
$aArr.Lista.Tag.Fila = 48

$sub = $pestVel.Paneles['Ajuste fino']
Grid-On $sub
Inter-Ajuste $sub 0 'respuesta' 'Prioridad al programa que estás usando' 'El procesador atiende primero la ventana que tenés adelante.'
Inter-Ajuste $sub 66 'nucleos' 'Todos los núcleos siempre activos' 'El procesador no "duerme" núcleos: responde al instante. Gasta un poco más.'
Inter-Ajuste $sub 132 'throttling' 'Sin frenos de energía' 'Windows deja de bajarle la potencia a los programas que están atrás.'
Inter-Ajuste $sub 198 'menus' 'Menús instantáneos' 'Los menús y las listas se abren sin la pequeña espera de siempre.'
Inter-Ajuste $sub 264 'arranqueapps' 'Programas de inicio sin espera' 'Al prender la PC, los programas arrancan sin la demora que pone Windows.'
Inter-Ajuste $sub 330 'cierre' 'Apagado y cierre más rápidos' 'La PC se apaga más rápido y espera menos a los programas trabados.'
$aServ = Armar-PestanaApps $pestVel.Paneles['Servicios'] 'Partes de Windows que casi nadie usa y trabajan siempre por atrás. Apagarlas libera memoria. Leé el aviso de cada una antes de apagarla.' @(@{ Texto = 'Todos'; Valor = '' }, @{ Texto = 'Encendidos'; Valor = 'on' }, @{ Texto = 'Apagados'; Valor = 'off' }) 'Apagar marcados' 'Volver a encender marcados' 'Tocá "Actualizar lista".'
$sub = $pestInicio.Paneles['Puntaje']
$btnPruebaPC = New-Boton 'Medir el rendimiento de la PC' 400 52 $true
$btnPruebaPC.Font = $fSub
$sub.Controls.Add((Reg $btnPruebaPC 'full'))
$cardPun = New-Tarjeta $sub 64 124
$cardPun.Controls.Add((New-Texto 'Puntaje' 20 12 140 20 $fDesc $cTexto2))
$lblPuntaje = New-Texto '-' 20 32 160 60 (New-Object System.Drawing.Font('Segoe UI Semibold', 36)) $cTexto
$cardPun.Controls.Add($lblPuntaje)
$cardPun.Controls.Add((New-Texto 'de 100' 22 94 140 20 $fChica $cTexto2))
$lblPunDet = New-Texto '' 190 20 300 90 $fNormal $cTexto
$cardPun.Controls.Add((Reg $lblPunDet 'full' 0 -1 12))
Agregar-Nota $sub 196 'Medí antes y después de optimizar para comparar. Cada prueba queda guardada acá abajo.' 22
$listaPruebas = New-ListaLinda $false 38 $fNormal 'Todavía no hiciste ninguna prueba.'
$listaPruebas.Location = New-Object System.Drawing.Point(0, 224)
$sub.Controls.Add((Reg $listaPruebas 'full' 0 0))

# ==========================================================
#   SECCIÓN: Limpieza
# ==========================================================
$sLim = Nueva-Seccion 'Limpieza' 'Limpieza' 'Liberá espacio sin perder nada tuyo.'
$pestLim = New-Pestanas $sLim 70 @('Limpiar', 'Grandes y viejos', 'Duplicados', 'Qué ocupa', 'Restos')
# Mini gráficos en vivo arriba a la derecha (se actualizan solos con el estado del equipo)
$script:gaugeRendMetric = 'ram'
$script:gaugeRend = New-MiniGauge 'MEMORIA (en vivo)' $cViol
$script:gaugeRend.Location = New-Object System.Drawing.Point(560, 6)
$sVel.Controls.Add((Reg $script:gaugeRend 'der' 0 -1 10)); $script:gaugeRend.Top = 6
$script:gaugeLim = New-MiniGauge 'DISCO (en vivo)' $cAmarillo
$script:gaugeLim.Location = New-Object System.Drawing.Point(560, 6)
$sLim.Controls.Add((Reg $script:gaugeLim 'der' 0 -1 10)); $script:gaugeLim.Top = 6
function Actualizar-Gauges($d) {
    if (-not $d) { return }
    if ($script:gaugeRend) {
        if ($script:gaugeRendMetric -eq 'cpu') {
            $script:gaugeRend.Tag.Pct = [int]$d.CPU; $script:gaugeRend.Tag.Val = ([string][int]$d.CPU + '% en uso')
        } else {
            $pct = 0; $val = '-'
            if ($d.MEMTOTAL) { $pct = [int]((1 - $d.MEMLIBRE / $d.MEMTOTAL) * 100); $val = (Tamano ($d.MEMTOTAL - $d.MEMLIBRE)) + ' de ' + (Tamano $d.MEMTOTAL) }
            $script:gaugeRend.Tag.Pct = $pct; $script:gaugeRend.Tag.Val = $val
        }
        $script:gaugeRend.Invalidate()
    }
    if ($script:gaugeLim) {
        $pct = 0; $val = '-'
        if ($d.DISCOT) { $pct = [int]((1 - $d.DISCO / $d.DISCOT) * 100); $val = (Tamano $d.DISCO) + ' libres' }
        $script:gaugeLim.Tag.Pct = $pct; $script:gaugeLim.Tag.Val = $val; $script:gaugeLim.Invalidate()
    }
}
Agregar-Interruptor $pestLim.Paneles['Limpiar'] 0 'autolimpieza' 'Limpieza automática semanal' 'Los domingos se borran solos los temporales, aunque el programa esté cerrado.' { param($k) $null = Iniciar-Tarea $tAutoLimpieza 'on' } { param($k) $null = Iniciar-Tarea $tAutoLimpieza 'off' }
$aLim = Armar-PestanaApps $pestLim.Paneles['Limpiar'] 'Marcá qué borrar. Ninguna de estas cosas son archivos tuyos: son restos que Windows y los programas vuelven a crear si los necesitan.' @(@{ Texto = 'Todo'; Valor = '' }, @{ Texto = 'Recomendado'; Valor = 'rec' }) 'Limpiar lo marcado' 'Analizar de nuevo' 'Tocá "Actualizar lista" para ver cuánto se puede liberar (tarda unos minutos, no borra nada).' 66
Estilo-Boton $aLim.Si $true
$aGrandes = Armar-PestanaApps $pestLim.Paneles['Grandes y viejos'] 'Archivos de más de 300 MB y descargas de hace más de 3 meses. Se mandan a la papelera: si te arrepentís, los recuperás de ahí.' @(@{ Texto = 'Todos'; Valor = '' }, @{ Texto = 'Grandes'; Valor = 'grande' }, @{ Texto = 'Descargas viejas'; Valor = 'vieja' }) 'Mandar a la papelera' 'Abrir la carpeta del marcado' 'Tocá "Actualizar lista" para buscar.'

$aDup = Armar-PestanaApps $pestLim.Paneles['Duplicados'] 'Archivos repetidos en tus carpetas. El más viejo de cada grupo queda como "Original" y las copias ya vienen marcadas. Van a la papelera.' @(@{ Texto = 'Todos'; Valor = '' }, @{ Texto = 'Solo copias'; Valor = 'copia' }) 'Mandar a la papelera' 'Abrir la carpeta del marcado' 'Tocá "Actualizar lista" para buscar (puede tardar).'
$sub = $pestLim.Paneles['Qué ocupa']
$btnSubir = New-Boton 'Subir' 90 34
$sub.Controls.Add($btnSubir)
$lblRuta = New-Texto 'C:\' 100 0 300 34 $fNegrita $cTexto
$lblRuta.TextAlign = 'MiddleLeft'; $lblRuta.AutoEllipsis = $true
$sub.Controls.Add((Reg $lblRuta 'full' 0 -1 130))
$btnMedir = New-Boton 'Medir' 120 34 $true
$sub.Controls.Add((Reg $btnMedir 'der'))
$listaOcupa = New-ListaLinda $false 40 $fNormal 'Tocá "Medir" para ver qué ocupa más lugar en el disco.'
$listaOcupa.Location = New-Object System.Drawing.Point(0, 44)
$sub.Controls.Add((Reg $listaOcupa 'full' 0 30))
$sub.Controls.Add((Reg (New-Texto 'Tocá una carpeta para ver qué hay adentro. Las más pesadas aparecen arriba.' 0 0 400 24 $fChica $cTexto2) 'full' 26))
$aRestos = Armar-PestanaApps $pestLim.Paneles['Restos'] 'Carpetas de programas que parecen desinstalados y no se usan hace más de un año. Revisá cada una antes: van a la papelera por si te equivocás.' @(@{ Texto = 'Todos'; Valor = '' }) 'Mandar a la papelera' 'Abrir la carpeta del marcado' 'Tocá "Actualizar lista" para buscar.'

# ==========================================================
#   SECCIÓN: Gaming
# ==========================================================
$sGam = Nueva-Seccion 'Juegos' 'Juegos' 'Más FPS, menos cortes y menos lag.'
$pestGam = New-Pestanas $sGam 70 @('Modo gaming', 'Gráficos', 'Ajuste fino', 'Mis juegos')
$sub = $pestGam.Paneles['Modo gaming']
$btnGamingSi = New-Boton 'Activar modo gaming' 200 50 $true
$btnGamingSi.Location = New-Object System.Drawing.Point(0, 0)
$sub.Controls.Add((Reg $btnGamingSi 'h0'))
$btnGamingNo = New-Boton 'Desactivar modo gaming' 200 50
$btnGamingNo.Location = New-Object System.Drawing.Point(0, 0)
$sub.Controls.Add((Reg $btnGamingNo 'h1'))
Agregar-Nota $sub 56 'Modo gaming = máximo rendimiento + modo juego + sin grabación de fondo + sin avisos de Windows, todo junto.' 22
Inter-Ajuste $sub 90 'gamemode' 'Modo juego de Windows' 'Windows le da prioridad al juego que tengas abierto.'
Inter-Ajuste $sub 156 'dvr' 'Grabación de fondo apagada' 'Windows deja de grabar los juegos por atrás: más FPS.'
Inter-Ajuste $sub 222 'mouse' 'Mouse sin aceleración' 'El mouse responde igual siempre: mejor para apuntar.'
$null = Agregar-Fila $sub 288 'Liberar memoria en espera' 'Vacía la memoria que Windows guarda "por las dudas". Ideal antes de jugar para evitar tirones.' $tMemEspera
$sub = $pestGam.Paneles['Gráficos']
$script:GridIcono = 'juegos'; Grid-On $sub
Inter-Ajuste $sub 0 'hags' 'Programación de GPU por hardware' 'Menos demora en placas de video modernas. Necesita reiniciar.'
Inter-Ajuste $sub 66 'ventana' 'Optimización para juegos en ventana' 'Los juegos en ventana o sin bordes andan más fluidos.'
Inter-Ajuste $sub 132 'pantallacompleta' 'Pantalla completa real' 'Los juegos en pantalla completa toman el control total: menos demora.'
Inter-Ajuste $sub 198 'vbs' 'Aislamiento del núcleo apagado' 'Puede dar bastantes más FPS. OJO: baja un poco la protección. Necesita reiniciar.'
$btnDrivers = Agregar-Fila $sub 264 'Drivers de video' 'Revisa si los drivers de tu placa de video están viejos y te lleva a actualizarlos.'
$sub = $pestGam.Paneles['Ajuste fino']
Grid-On $sub
Inter-Ajuste $sub 0 'mmcss' 'Prioridad máxima para juegos' 'Windows le da al juego más procesador y placa de video que a todo lo demás.'
Inter-Ajuste $sub 66 'red' 'Red sin límites en juegos' 'Windows deja de frenar internet cuando hay juegos o videos abiertos.'
Inter-Ajuste $sub 132 'nagle' 'Menos lag en juegos online' 'Manda los datos al instante. Se nota al reiniciar la PC.'
Inter-Ajuste $sub 198 'timer' 'Temporizador de alta precisión' 'Respuestas más exactas del sistema: menos tirones. Necesita reiniciar.'
Inter-Ajuste $sub 264 'usb' 'USB sin ahorro de energía' 'Windows no "duerme" el mouse, el teclado ni el joystick: menos retraso. Necesita reiniciar.'
Inter-Ajuste $sub 330 'redahorro' 'Placa de red sin ahorro de energía' 'La conexión no se adormece para ahorrar energía: mejor ping. Necesita reiniciar.'
Inter-Ajuste $sub 396 'entrega' 'Sin compartir actualizaciones' 'Windows deja de usar tu internet para mandarles actualizaciones a otras PCs.'
Agregar-Nota $sub 466 'Antes del primer cambio de esta pestaña se crea un punto de restauración. Si algún juego anda raro, apagalo acá mismo.' 40
$aJuegos = Armar-PestanaApps $pestGam.Paneles['Mis juegos'] 'Tus juegos se abren con la placa de video más potente y con prioridad alta en el procesador. "Buscar mis juegos" encuentra los de Steam, Epic y Riot.' @(@{ Texto = 'Todos'; Valor = '' }) 'Buscar mis juegos' 'Quitar los marcados' 'Tocá "Buscar mis juegos" o "Agregar a mano".'
Estilo-Boton $aJuegos.Si $true
$aJuegos.Actualizar.Text = 'Agregar a mano'

# ==========================================================
#   SECCIÓN: Internet
# ==========================================================
$sNet = Nueva-Seccion 'Internet' 'Internet' 'Medí tu conexión, cambiá el DNS y bloqueá páginas.'
$pestNet = New-Pestanas $sNet 70 @('Prueba', 'DNS', 'Bloquear webs', 'En vivo', 'Mi red', 'Reparar')
$sub = $pestNet.Paneles['Prueba']
$btnPrueba = New-Boton 'Probar mi conexión' 400 52 $true
$btnPrueba.Font = $fSub
$sub.Controls.Add((Reg $btnPrueba 'full'))
$cardRes = New-Tarjeta $sub 66 124
$cardRes.Controls.Add((New-Texto 'Descarga' 20 12 200 20 $fDesc $cTexto2))
$lblMbps = New-Texto '-' 20 34 220 50 $fEnorme $cTexto
$cardRes.Controls.Add($lblMbps)
$cardRes.Controls.Add((New-Texto 'Mbps' 22 88 200 20 $fChica $cTexto2))
$cardRes.Controls.Add((New-Texto 'Demora (ping)' 250 12 200 20 $fDesc $cTexto2))
$lblPing = New-Texto '-' 250 34 220 50 $fEnorme $cTexto
$cardRes.Controls.Add($lblPing)
$cardRes.Controls.Add((New-Texto 'milisegundos (menos es mejor)' 252 88 220 20 $fChica $cTexto2))
Agregar-Nota $sub 204 'Mide la velocidad de descarga y la demora con Google, Cloudflare y servidores de juegos de Brasil y EE.UU. El detalle aparece abajo a la derecha.' 44

$sub = $pestNet.Paneles['DNS']
$script:GridIcono = 'internet'; Grid-On $sub 0 116
Agregar-Nota $sub 0 'El DNS es como la "guía telefónica" de internet. Cambiarlo puede hacer que las páginas abran más rápido o bloquear publicidad. El violeta es el que usás ahora.' 42
$DnsOpciones = @(
    @{ N = 'Automático'; S = @(); D = 'El de tu compañía de internet. Es lo normal.' }
    @{ N = 'Rápido (Cloudflare)'; S = @('1.1.1.1', '1.0.0.1'); D = 'Suele abrir las páginas más rápido y es más privado.' }
    @{ N = 'Google'; S = @('8.8.8.8', '8.8.4.4'); D = 'Rápido y estable.' }
    @{ N = 'Sin publicidad (AdGuard)'; S = @('94.140.14.14', '94.140.15.15'); D = 'Bloquea gran parte de la publicidad en todos los programas.' }
    @{ N = 'Familiar (bloquea adultos)'; S = @('208.67.222.123', '208.67.220.123'); D = 'Bloquea las páginas para adultos. No restringe YouTube ni Google.' }
)
$botonesDns = @{}
$yd = 50
foreach ($o in $DnsOpciones) {
    $b = Agregar-Fila $sub $yd $o.N $o.D
    $b.Tag = $o
    $b.Add_Click({
        $script:DnsElegido = $this.Tag
        if ((Es-DnsFamiliar) -and ($this.Tag.S -join ',') -notlike '208.67.222.123*') { Pedir-Clave 'Cambiar el DNS "Familiar" deja ver páginas para adultos. Hace falta la contraseña.' { $null = Iniciar-Tarea $tDns @{ N = $script:DnsElegido.N; S = $script:DnsElegido.S } } }
        else { $null = Iniciar-Tarea $tDns @{ N = $this.Tag.N; S = $this.Tag.S } }
    })
    $botonesDns[($o.S -join ',')] = $b
    $yd += 56
}

$sub = $pestNet.Paneles['Bloquear webs']
$TextoAyudaWeb = 'Pegá una o varias páginas (o links enteros) y tocá "Bloquear".'
$lblClave = New-Texto '' 0 0 10 10 $fNegrita $cAmarillo
$btnClave = New-Boton 'Poner contraseña' 220 30 $true
$txtWeb = New-Object System.Windows.Forms.TextBox
$txtWeb.Multiline = $true; $txtWeb.ScrollBars = 'None'; $txtWeb.WordWrap = $true; $txtWeb.AcceptsReturn = $true
$txtWeb.BackColor = $cPanel; $txtWeb.ForeColor = $cTexto; $txtWeb.BorderStyle = 'FixedSingle'
$txtWeb.Font = New-Object System.Drawing.Font('Segoe UI', 11)
$txtWeb.Location = New-Object System.Drawing.Point(0, 24)
$txtWeb.Height = 36
$sub.Controls.Add((Reg $txtWeb 'full' 0 -1 140))
$btnBloquear = New-Boton 'Bloquear' 130 36 $true
$btnBloquear.Top = 24
$sub.Controls.Add((Reg $btnBloquear 'der'))
$lblDetectadas = New-Texto $TextoAyudaWeb 0 0 400 22 $fDesc $cTexto2
$sub.Controls.Add((Reg $lblDetectadas 'full'))
$sub.Controls.Add((New-Texto 'Ver:' 0 68 50 32 $fDesc $cTexto2))
$ListasRapidas = @{ redes = @('facebook.com', 'instagram.com', 'tiktok.com', 'x.com', 'twitter.com', 'snapchat.com', 'reddit.com', 'm.facebook.com', 'web.facebook.com', 'fb.com', 'mobile.twitter.com', 'threads.net', 'threads.com', 'pinterest.com', 'tumblr.com', 'bsky.app', '9gag.com', 'kwai.com', 'likee.video', 'bereal.com', 'vk.com', 'ifunny.co', 'tiktokv.com'); videos = @('youtube.com', 'm.youtube.com', 'youtu.be', 'twitch.tv', 'm.twitch.tv', 'netflix.com', 'kick.com', 'primevideo.com', 'disneyplus.com', 'max.com', 'hbomax.com', 'paramountplus.com', 'crunchyroll.com', 'dailymotion.com', 'vimeo.com', 'rumble.com', 'pluto.tv', 'mubi.com', 'vix.com'); apuestas = @('bet365.com', 'bet365.bet.ar', 'betano.com', 'betano.bet.ar', 'codere.com', 'codere.bet.ar', 'bplay.bet.ar', 'stake.com', 'stake.us', 'betsson.com', 'betsson.bet.ar', 'betwarrior.bet.ar', '1xbet.com', 'betway.com', 'bwin.com', 'williamhill.com', 'betfair.com', 'pokerstars.com', '888casino.com', '888sport.com', 'sportsbet.io', 'roobet.com', 'rollbit.com', 'bc.game', 'binomo.com', 'iqoption.com', 'olymptrade.com', 'pocketoption.com', 'quotex.io', 'expertoption.com', 'deriv.com'); adultos = @('pornhub.com', 'xvideos.com', 'xvideos.es', 'xvideos2.com', 'xnxx.com', 'xnxx.es', 'xhamster.com', 'xhamster.desi', 'redtube.com', 'youporn.com', 'tube8.com', 'spankbang.com', 'eporner.com', 'txxx.com', 'hclips.com', 'porn.com', 'beeg.com', 'tnaflix.com', 'empflix.com', 'drtuber.com', 'sunporno.com', 'motherless.com', 'pornhd.com', 'porntrex.com', 'youjizz.com', 'thumbzilla.com', '4tube.com', 'porntube.com', 'fuq.com', 'hqporner.com', 'daftsex.com', 'cumlouder.com', 'brazzers.com', 'onlyfans.com', 'fansly.com', 'chaturbate.com', 'stripchat.com', 'bongacams.com', 'livejasmin.com', 'cam4.com', 'camsoda.com', 'myfreecams.com', 'rule34.xxx', 'e-hentai.org', 'nhentai.net', 'hanime.tv', '3movs.com', 'pornone.com', 'perfectgirls.net', 'noodlemagazine.com', 'faphouse.com', 'manyvids.com', 'clips4sale.com', 'erome.com', 'redgifs.com', 'imagefap.com', 'xxxbunker.com', 'pornpics.com', 'sxyprn.com', 'tktube.com', 'pornhub.org', 'xhamster2.com', 'xhamster3.com', 'xhamsterlive.com', 'tubegalore.com', 'ixxx.com', 'pornmd.com', 'heavy-r.com', 'pornoxo.com', 'gotporn.com', 'vporn.com', 'nuvid.com', 'porn300.com', 'zbporn.com', 'anyporn.com', 'thisvid.com', 'camwhores.tv', 'flirt4free.com', 'streamate.com', 'jerkmate.com', 'fanvue.com', 'loyalfans.com', 'scrolller.com', 'gelbooru.com', 'rule34.paheal.net', 'f95zone.to', 'hentaihaven.xxx', 'hitomi.la'); mensajeria = @('telegram.org', 'web.telegram.org', 't.me', 'telegram.me', 'telegram.dog', 'desktop.telegram.org', 'tx.me') }
$script:CatsMarcadas = @{}
$botonesCat = @()
$xc = 56
foreach ($cat in @(@('Bloqueadas', ''), @('Redes', 'redes'), @('Videos', 'videos'), @('Apuestas', 'apuestas'), @('Adultos', 'adultos'), @('Mensajería', 'mensajeria'))) {
    $bc = New-Boton $cat[0] 100 32
    $bc.Width = [System.Windows.Forms.TextRenderer]::MeasureText($cat[0], $fNegrita).Width + 30
    $bc.Location = New-Object System.Drawing.Point($xc, 68)
    $bc.Tag = $cat[1]
    $bc.Add_Click({ Elegir-VistaWeb ([string]$this.Tag) })
    $sub.Controls.Add($bc)
    $botonesCat += $bc
    $xc += $bc.Width + 6
}
$sub.Controls.Add((New-Texto 'Buscar:' 0 108 50 30 $fDesc $cTexto2))
$txtBuscarWeb = New-Object System.Windows.Forms.TextBox
$txtBuscarWeb.BackColor = $cPanel; $txtBuscarWeb.ForeColor = $cTexto; $txtBuscarWeb.BorderStyle = 'FixedSingle'
$txtBuscarWeb.Font = New-Object System.Drawing.Font('Segoe UI', 11)
$txtBuscarWeb.Location = New-Object System.Drawing.Point(56, 108)
$sub.Controls.Add((Reg $txtBuscarWeb 'full' 0 -1 344))
$btnClave.Width = 200
$btnClave.Top = 106
$sub.Controls.Add((Reg $btnClave 'der'))
$btnCandados = New-Boton '🔒 Candados' 132 30
$btnCandados.Top = 106
$sub.Controls.Add((Reg $btnCandados 'der' 0 -1 206))
$listaWebs = New-ListaLinda $true 40 $fNormal 'No hay páginas bloqueadas.'
$listaWebs.Location = New-Object System.Drawing.Point(0, 146)
$sub.Controls.Add((Reg $listaWebs 'full' 0 56))
$btnDesbloquear = New-Boton 'Desbloquear las marcadas' 200 44
$sub.Controls.Add((Reg $btnDesbloquear 'h0' 46))
$btnTodasWebs = New-Boton 'Marcar todas' 200 44
$sub.Controls.Add((Reg $btnTodasWebs 'h1' 46))
$listaWebs.Tag.BtnTodas = $btnTodasWebs

$sub = $pestNet.Paneles['Mi red']
$btnMiRed = New-Boton 'Buscar aparatos conectados' 400 46 $true
$sub.Controls.Add((Reg $btnMiRed 'full'))
$listaRed = New-ListaLinda $false 56 $fNormal 'Tocá el botón para ver qué celulares, PCs, televisores y otros aparatos están en tu red.'
$listaRed.Location = New-Object System.Drawing.Point(0, 56)
$sub.Controls.Add((Reg $listaRed 'full' 0 30))
$sub.Controls.Add((Reg (New-Texto 'Si ves algo que no reconocés, cambiá la contraseña del WiFi desde la configuración del router.' 0 0 400 24 $fChica $cTexto2) 'full' 26))

$sub = $pestNet.Paneles['Reparar']
Grid-On $sub 0 116
$null = Agregar-Fila $sub 0 'Limpiar DNS' 'Borra la memoria de direcciones. Sirve si una página no abre o abre una vieja.' $tRedFlush
$null = Agregar-Fila $sub 58 'Renovar conexión' 'Pide una dirección nueva al router. Se corta internet unos segundos.' $tRedRenovar
$btnRedReset = Agregar-Fila $sub 116 'Reiniciar la red de Windows' 'Para cuando internet anda mal y nada lo arregla. Después hay que reiniciar la PC.'

# --- En vivo: qué programas usan internet ahora ---
$sub = $pestNet.Paneles['En vivo']
$btnNetAct = New-Boton 'Actualizar' 400 46 $true
$sub.Controls.Add((Reg $btnNetAct 'full'))
$lblNetInfo = New-Texto 'Programas que están usando internet ahora (incluye los que mandan datos). Marcá los que quieras y cerralos o bloqueales el internet. Todo se puede desbloquear.' 0 54 400 40 $fDesc $cTexto2
$sub.Controls.Add((Reg $lblNetInfo 'full'))
$listaNet = New-ListaLinda $true 48 $fNormal 'Tocá "Actualizar" para ver qué programas están usando internet.'
$listaNet.Location = New-Object System.Drawing.Point(0, 98)
$sub.Controls.Add((Reg $listaNet 'full' 0 110))
$btnNetCortar = New-Boton 'Bloquearles el internet' 200 44 $true
$sub.Controls.Add((Reg $btnNetCortar 'h0' 100))
$btnNetCerrar = New-Boton 'Cerrar las marcadas' 200 44
$sub.Controls.Add((Reg $btnNetCerrar 'h1' 100))
$btnNetTodas = New-Boton 'Marcar todas' 200 44
$sub.Controls.Add((Reg $btnNetTodas 'h0' 48))
$listaNet.Tag.BtnTodas = $btnNetTodas
$btnNetReact = New-Boton 'Desbloquear' 200 44
$sub.Controls.Add((Reg $btnNetReact 'h1' 48))

function Llenar-Net {
    $d = $Sync.Datos
    if (-not $d) { return }
    $items = @()
    foreach ($a in @($d.Lista)) {
        if (-not $a) { continue }
        $s2 = [string]$a.Con + ' conexión'; if ($a.Con -ne 1) { $s2 = [string]$a.Con + ' conexiones' }
        if ($a.Hosts -gt 1) { $s2 += ' · a ' + $a.Hosts + ' servidores' }
        $eti = 'activo'; $col = $cVerde
        if ($a.Sis) { $eti = 'Windows'; $col = $cTexto2 }
        $items += , @{ T = [string]$a.N; S = $s2; E = $eti; C = $col; D = $a }
    }
    Lista-Poner $listaNet $items
    $n = [int]$d.Cortados
    if ($n -gt 0) { $btnNetReact.Text = 'Desbloquear (' + $n + ')' } else { $btnNetReact.Text = 'Desbloquear' }
    $btnNetReact.Invalidate()
}
$btnNetAct.Add_Click({ $null = Iniciar-Tarea $tNetUso $null { Llenar-Net } })
$btnNetTodas.Add_Click({ Lista-MarcarTodas $listaNet })
$btnNetCortar.Add_Click({
    $sel = @(Lista-Marcadas $listaNet)
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Primero marcá los programas a los que querés bloquearles el internet.'; return }
    $script:NetSel = $sel
    Mostrar-Confirmacion ('¿Bloquearle el internet a ' + $sel.Count + ' programa(s)?' + "`n`n" + 'No se cierran: siguen abiertos pero sin internet. Lo desbloqueás cuando quieras con "Desbloquear".') 'Sí, bloquear' { $null = Iniciar-Tarea $tNetCortar $script:NetSel { Iniciar-Tarea $tNetUso $null { Llenar-Net } } }
})
$btnNetCerrar.Add_Click({
    $sel = @(Lista-Marcadas $listaNet)
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Primero marcá los programas que querés cerrar.'; return }
    $haySis = $false; foreach ($x in $sel) { if ($x.Sis) { $haySis = $true } }
    $adv = ''
    if ($haySis) { $adv = "`n`nOjo: marcaste componentes de Windows. Cerrarlos puede hacer que algo deje de andar hasta reiniciar la PC." }
    $script:NetSel = $sel
    Mostrar-Confirmacion ('¿Cerrar ' + $sel.Count + ' programa(s)?' + "`n`nSi tenés algo sin guardar ahí, se pierde. Guardalo antes." + $adv) 'Sí, cerrar' { $null = Iniciar-Tarea $tNetCerrar $script:NetSel { Iniciar-Tarea $tNetUso $null { Llenar-Net } } }
})
$btnNetReact.Add_Click({ $null = Iniciar-Tarea $tNetReactivar $null { Iniciar-Tarea $tNetUso $null { Llenar-Net } } })

# ==========================================================
#   SECCIÓN: Productividad
# ==========================================================
$sProd = Nueva-Seccion 'Productividad' 'Productividad' 'Concentrate, trabajá por bloques y mantené todo ordenado.'
$pestProd = New-Pestanas $sProd 70 @('Concentración', 'Pomodoro', 'Escritorio y atajos')
$sub = $pestProd.Paneles['Concentración']
$sub.Controls.Add((New-Texto 'Durante:' 0 4 70 30 $fNegrita $cTexto))
$segDuracion = New-Segmentos $sub 72 0 @(@{ Texto = '25 min'; Valor = '25' }, @{ Texto = '1 hora'; Valor = '60' }, @{ Texto = '2 horas'; Valor = '120' }, @{ Texto = 'Hasta que la termine'; Valor = '0' }) $null 34
Segmentos-Marcar $segDuracion '60'
$sub.Controls.Add((New-Texto 'Cerrar juegos y Discord:' 0 46 170 30 $fNegrita $cTexto))
$segCerrarJ = New-Segmentos $sub 172 42 @(@{ Texto = 'Sí'; Valor = 'si' }, @{ Texto = 'No'; Valor = 'no' }) $null 34
Segmentos-Marcar $segCerrarJ 'si'
$lblConc = New-Texto 'Marcá las páginas que te distraen. Se bloquean y se apagan los avisos de Windows. Termina sola a la hora elegida.' 0 84 400 40 $fDesc $cTexto2
$sub.Controls.Add((Reg $lblConc 'full'))
$txtSitio = New-Object System.Windows.Forms.TextBox
$txtSitio.BackColor = $cPanel; $txtSitio.ForeColor = $cTexto; $txtSitio.BorderStyle = 'FixedSingle'
$txtSitio.Font = New-Object System.Drawing.Font('Segoe UI', 11)
$txtSitio.Location = New-Object System.Drawing.Point(0, 128)
$sub.Controls.Add((Reg $txtSitio 'full' 0 -1 150))
$btnAgregarSitio = New-Boton 'Agregar página' 140 30
$btnAgregarSitio.Top = 128
$sub.Controls.Add((Reg $btnAgregarSitio 'der'))
$listaSitios = New-ListaLinda $true 36 $fNormal ''
$listaSitios.Location = New-Object System.Drawing.Point(0, 168)
$sub.Controls.Add((Reg $listaSitios 'full' 0 56))
$btnConcSi = New-Boton 'Empezar concentración' 200 44 $true
$sub.Controls.Add((Reg $btnConcSi 'h0' 46))
$btnConcNo = New-Boton 'Terminar ahora' 200 44
$sub.Controls.Add((Reg $btnConcNo 'h1' 46))

$sub = $pestProd.Paneles['Pomodoro']
Agregar-Nota $sub 0 'Trabajá concentrado un rato y descansá otro. Te avisa con un sonido y un cartel de Windows cuando cambia.' 42
$cardPomo = New-Tarjeta $sub 48 150
$lblPomoFase = New-Texto 'Listo para empezar' 0 14 400 26 $fSub $cAcentoSuave
$lblPomoFase.TextAlign = 'MiddleCenter'
$cardPomo.Controls.Add((Reg $lblPomoFase 'full'))
$lblPomo = New-Texto '25:00' 0 42 400 70 (New-Object System.Drawing.Font('Segoe UI Semibold', 40)) $cTexto
$lblPomo.TextAlign = 'MiddleCenter'
$cardPomo.Controls.Add((Reg $lblPomo 'full'))
$lblPomoHoy = New-Texto '' 0 114 400 24 $fDesc $cTexto2
$lblPomoHoy.TextAlign = 'MiddleCenter'
$cardPomo.Controls.Add((Reg $lblPomoHoy 'full'))
$sub.Controls.Add((New-Texto 'Trabajo:' 0 214 70 30 $fNegrita $cTexto))
$segPomoT = New-Segmentos $sub 76 210 @(@{ Texto = '25 min'; Valor = '25' }, @{ Texto = '45 min'; Valor = '45' }, @{ Texto = '50 min'; Valor = '50' }) { param($v) Pomo-Reiniciar } 34
Segmentos-Marcar $segPomoT '25'
$sub.Controls.Add((New-Texto 'Descanso:' 0 256 74 30 $fNegrita $cTexto))
$segPomoD = New-Segmentos $sub 76 252 @(@{ Texto = '5 min'; Valor = '5' }, @{ Texto = '10 min'; Valor = '10' }, @{ Texto = '15 min'; Valor = '15' }) $null 34
Segmentos-Marcar $segPomoD '5'
$btnPomo = New-Boton 'Empezar' 200 46 $true
$btnPomo.Location = New-Object System.Drawing.Point(0, 302)
$sub.Controls.Add((Reg $btnPomo 'h0'))
$btnPomoReset = New-Boton 'Reiniciar' 200 46
$btnPomoReset.Location = New-Object System.Drawing.Point(0, 302)
$sub.Controls.Add((Reg $btnPomoReset 'h1'))

$sub = $pestProd.Paneles['Escritorio y atajos']
$null = Agregar-Fila $sub 0 'Ordenar el escritorio' 'Pone cada archivo del escritorio en su carpeta (Imágenes, Documentos, etc.).' $tOrdenar
$null = Agregar-Fila $sub 58 'Deshacer el último orden' 'Devuelve los archivos al escritorio, como estaban.' $tDeshacerOrden
Inter-Ajuste $sub 116 'clip' 'Historial del portapapeles' 'Con Windows + V ves todo lo que copiaste, no solo lo último.'
Inter-Ajuste $sub 182 'toast' 'No molestar' 'No te aparecen avisos de Windows mientras trabajás o jugás.'

# ==========================================================
#   SECCIÓN: Desarrollo personal
# ==========================================================
$sDes = Nueva-Seccion 'Bienestar' 'Bienestar' 'Hábitos, cómo usás la PC, tu diario y pausas para cuidarte.'
$pestDes = New-Pestanas $sDes 70 @('Hábitos', 'Uso de la PC', 'Diario', 'Pausas')
$sub = $pestDes.Paneles['Hábitos']
Agregar-Nota $sub 0 'Tocá un hábito para marcarlo como hecho hoy. El número es tu racha de días seguidos.' 22
$script:EmojiHab = '💧'
$btnEmoji = New-Boton $script:EmojiHab 52 36
$btnEmoji.Font = New-Object System.Drawing.Font('Segoe UI Emoji', 14)
$btnEmoji.Location = New-Object System.Drawing.Point(0, 30)
$sub.Controls.Add($btnEmoji)
$txtHab = New-Object System.Windows.Forms.TextBox
$txtHab.BackColor = $cPanel; $txtHab.ForeColor = $cTexto; $txtHab.BorderStyle = 'FixedSingle'
$txtHab.Font = New-Object System.Drawing.Font('Segoe UI', 12)
$txtHab.Location = New-Object System.Drawing.Point(60, 32)
$sub.Controls.Add((Reg $txtHab 'full' 0 -1 140))
$btnAgregarHab = New-Boton 'Agregar hábito' 130 34 $true
$btnAgregarHab.Top = 31
$sub.Controls.Add((Reg $btnAgregarHab 'der'))
$listaHab = New-ListaLinda $true 46 (New-Object System.Drawing.Font('Segoe UI Emoji', 11)) 'Escribí un hábito (ej: "Tomar 2 litros de agua"), elegí un dibujito y tocá "Agregar hábito".'
$listaHab.Location = New-Object System.Drawing.Point(0, 78)
$sub.Controls.Add((Reg $listaHab 'full' 0 56))
$btnHabSemana = New-Boton 'Resumen de la semana' 200 44
$sub.Controls.Add((Reg $btnHabSemana 'h0' 46))
$btnHabEditar = New-Boton 'Borrar hábitos' 200 44
$sub.Controls.Add((Reg $btnHabEditar 'h1' 46))

$sub = $pestDes.Paneles['Uso de la PC']
$lblUsoTotal = New-Texto 'Hoy: -' 0 0 400 30 $fSub $cTexto
$sub.Controls.Add((Reg $lblUsoTotal 'full'))
$segUso = New-Segmentos $sub 0 36 @(@{ Texto = 'Hoy'; Valor = '0' }, @{ Texto = 'Ayer'; Valor = '1' }, @{ Texto = 'Últimos 7 días'; Valor = '7' }) { param($v) Llenar-Uso } 34
Segmentos-Marcar $segUso '0'
$listaUso = New-ListaLinda $false 40 $fNormal 'Todavía no hay datos. Se cuenta mientras el programa está abierto (podés minimizarlo).'
$listaUso.Location = New-Object System.Drawing.Point(0, 80)
$sub.Controls.Add((Reg $listaUso 'full' 0 30))
$notaUso = New-Texto 'Cuenta en qué programa estás mientras el Optimizador está abierto. Si no tocás nada por 2 minutos, no cuenta.' 0 0 400 26 $fChica $cTexto2
$sub.Controls.Add((Reg $notaUso 'full' 26))

$sub = $pestDes.Paneles['Diario']
$btnDiaAnt = New-Boton '<' 44 34
$btnDiaAnt.Location = New-Object System.Drawing.Point(0, 0)
$sub.Controls.Add($btnDiaAnt)
$lblDia = New-Texto '' 50 0 220 34 $fSub $cTexto
$lblDia.TextAlign = 'MiddleCenter'
$sub.Controls.Add($lblDia)
$btnDiaSig = New-Boton '>' 44 34
$btnDiaSig.Location = New-Object System.Drawing.Point(276, 0)
$sub.Controls.Add($btnDiaSig)
$sub.Controls.Add((New-Texto '¿Cómo te sentiste?' 0 46 140 34 $fNegrita $cTexto))
$segAnimo = New-Segmentos $sub 142 42 @(@{ Texto = 'Muy bien'; Valor = '5' }, @{ Texto = 'Bien'; Valor = '4' }, @{ Texto = 'Normal'; Valor = '3' }, @{ Texto = 'Mal'; Valor = '2' }, @{ Texto = 'Muy mal'; Valor = '1' }) { param($v) Guardar-Dia } 34
$txtDiario = New-Object System.Windows.Forms.TextBox
$txtDiario.Multiline = $true; $txtDiario.ScrollBars = 'None'; $txtDiario.WordWrap = $true; $txtDiario.AcceptsReturn = $true
$txtDiario.BackColor = $cPanel; $txtDiario.ForeColor = $cTexto; $txtDiario.BorderStyle = 'FixedSingle'
$txtDiario.Font = New-Object System.Drawing.Font('Segoe UI', 11)
$txtDiario.Location = New-Object System.Drawing.Point(0, 88)
$sub.Controls.Add((Reg $txtDiario 'full' 0 30))
$notaDiario = New-Texto 'Escribí lo que quieras: cómo te fue, qué aprendiste, qué agradecés. Se guarda solo en tu PC.' 0 0 400 24 $fChica $cTexto2
$sub.Controls.Add((Reg $notaDiario 'full' 24))

$sub = $pestDes.Paneles['Pausas']
Agregar-Nota $sub 0 'Te avisa con un cartel de Windows para que te cuides mientras usás la PC. Funciona con el programa abierto (podés minimizarlo).' 42
$SiPausa = { param($k) $script:Datos.Pausas[$k] = $true; Guardar-Datos; Poner-Interruptor $k $true; $script:ProxPausa[$k] = (Get-Date).AddMinutes($Pausas[$k].Min) }
$NoPausa = { param($k) $script:Datos.Pausas[$k] = $false; Guardar-Datos; Poner-Interruptor $k $false }
$Pausas = [ordered]@{
    vista = @{ T = 'Descansar la vista'; D = 'Cada 20 min: mirá algo lejos durante 20 segundos.'; Min = 20; Msj = 'Mirá algo lejos durante 20 segundos. Tus ojos te lo agradecen.' }
    agua = @{ T = 'Tomar agua'; D = 'Cada 1 hora: un vaso de agua.'; Min = 60; Msj = 'Es hora de tomar un vaso de agua.' }
    estirar = @{ T = 'Pararse y estirar'; D = 'Cada 50 min: levantate y estirá un par de minutos.'; Min = 50; Msj = 'Levantate y estirá las piernas y la espalda un par de minutos.' }
    postura = @{ T = 'Revisar la postura'; D = 'Cada 30 min: espalda derecha y hombros sueltos.'; Min = 30; Msj = 'Enderezá la espalda y aflojá los hombros.' }
}
$yp = 50
foreach ($k in $Pausas.Keys) { Agregar-Interruptor $sub $yp $k $Pausas[$k].T $Pausas[$k].D $SiPausa $NoPausa; $yp += 66 }

# ==========================================================
#   SECCIÓN: Seguridad
# ==========================================================
# ==========================================================
#   SECCIÓN: Windows 11 (quitar lo que no usás)
# ==========================================================
$sWin = Nueva-Seccion 'Windows 11' 'Windows 11' 'Sacale a Windows 11 lo que no usás. Todo se puede volver atrás.'
$btnWinReco = New-Boton 'Aplicar recomendado' 200 40 $true
$btnWinReco.Location = New-Object System.Drawing.Point(0, 72)
$sWin.Controls.Add($btnWinReco)
$btnWinRev = New-Boton 'Revertir todo' 160 40
$btnWinRev.Location = New-Object System.Drawing.Point(210, 72)
$sWin.Controls.Add($btnWinRev)
$btnWinReco.Add_Click({ Mostrar-Confirmacion ('¿Aplicar todo lo recomendado de Windows 11?' + "`n`n" + 'Activa de una vez lo seguro: privacidad, IA, buscador, barra, explorador y sistema. No toca Windows Update ni BitLocker. Todo se puede revertir.') 'Sí, aplicar' { $null = Iniciar-Tarea $tWinReco $null } })
$btnWinRev.Add_Click({ Mostrar-Confirmacion ('¿Volver todo a como estaba?' + "`n`n" + 'Apaga todos los ajustes de Windows 11 que hayas activado y restaura los valores originales.') 'Sí, revertir' { $null = Iniciar-Tarea $tWinRevertir $null } })
$pestWin = New-Pestanas $sWin 122 @('Privacidad', 'IA', 'Inicio', 'Barra', 'Explorador', 'Sistema', 'Updates')

# --- pestaña Privacidad ---
$subW = $pestWin.Paneles['Privacidad']
$script:GridIcono = 'windows'
Grid-On $subW
Inter-Ajuste $subW 0 'w_defender' 'No enviar muestras a Microsoft Defender' 'Defender deja de subir archivos de ejemplo a Microsoft.'
Inter-Ajuste $subW 66 'w_ubic' 'Ubicación apagada' 'Windows y las apps dejan de usar tu ubicación.'
Inter-Ajuste $subW 132 'w_finddev' '"Encontrar mi dispositivo" apagado' 'Windows deja de rastrear dónde está la PC.'
Inter-Ajuste $subW 198 'w_tipsbloqueo' 'Sin datos curiosos en la pantalla de bloqueo' 'Saca los textos y sugerencias de la pantalla de bloqueo.'
Inter-Ajuste $subW 264 'w_ads365' 'Sin anuncios de Microsoft 365 en Configuración' 'Saca la publicidad de Office en la pantalla de Configuración.'
Inter-Ajuste $subW 330 'w_homeconfig' 'Sin página de Inicio en Configuración' 'Configuración abre directo en la lista, sin la portada con avisos.'

# --- pestaña IA ---
$subW = $pestWin.Paneles['IA']
Grid-On $subW
Inter-Ajuste $subW 0 'w_recall' 'Windows Recall apagado' 'Windows deja de sacar capturas de lo que hacés para su memoria con IA.'
Inter-Ajuste $subW 66 'w_aisvc' 'Servicio de IA sin arrancar solo' 'El componente de IA de Windows no se inicia solo.'
Inter-Ajuste $subW 132 'w_officecop' 'Copilot de Office apagado' 'Saca Copilot de Word, Excel y los demás de Office.'
Inter-Ajuste $subW 198 'w_paintai' 'IA de Paint apagada' 'Saca las funciones de IA del Paint.'
Inter-Ajuste $subW 264 'w_notepadai' 'IA del Bloc de notas apagada' 'Saca las funciones de IA del Bloc de notas.'
Inter-Ajuste $subW 330 'w_edgeai' 'IA de Edge apagada' 'Saca las funciones de IA del navegador Edge.'
Inter-Ajuste $subW 396 'w_chromeai' 'IA de Chrome apagada' 'Saca las funciones de IA del navegador Chrome.'

# --- pestaña Inicio ---
$subW = $pestWin.Paneles['Inicio']
Grid-On $subW
Inter-Ajuste $subW 0 'w_bing' 'Buscador del Inicio sin internet (Bing)' 'El buscador del menú Inicio no muestra resultados web ni Copilot.'
Inter-Ajuste $subW 66 'w_cloudsearch' 'Buscar sin tu cuenta de Microsoft' 'El buscador no usa archivos de tu cuenta en la nube.'
Inter-Ajuste $subW 132 'w_storesug' 'Sin sugerencias de la Tienda al buscar' 'El buscador no sugiere apps de la Microsoft Store.'
Inter-Ajuste $subW 198 'w_webview' 'Menú Inicio más liviano' 'El menú Inicio no carga contenido web extra.'
Inter-Ajuste $subW 264 'w_startrec' 'Sin "Recomendado" en el Inicio' 'Saca la lista de archivos y apps recomendados del menú Inicio.'
Inter-Ajuste $subW 330 'w_startphone' 'Sin Phone Link en el Inicio' 'Saca el panel del celular del menú Inicio.'
Inter-Ajuste $subW 396 'w_startuser' 'Ocultar tu cuenta en el Inicio' 'No muestra tu nombre y correo abajo del menú Inicio.'

# --- pestaña Barra ---
$subW = $pestWin.Paneles['Barra']
Grid-On $subW
Inter-Ajuste $subW 0 'w_tbizq' 'Botones de la barra a la izquierda' 'Pone los iconos de la barra de tareas a la izquierda, como Windows 10.'
Inter-Ajuste $subW 66 'w_taskview' 'Sin botón "Vista de tareas"' 'Saca el botón de vista de tareas de la barra.'
Inter-Ajuste $subW 132 'w_endtask' '"Finalizar tarea" con clic derecho' 'Agrega "Finalizar tarea" al tocar con el botón derecho en la barra.'
Inter-Ajuste $subW 198 'w_lastactive' 'Clic en el icono abre la última ventana' 'Al tocar un icono agrupado, abre directo la última ventana que usaste.'
Inter-Ajuste $subW 264 'w_nosnap' 'Sin acomodo automático de ventanas' 'Las ventanas no se acomodan solas al arrastrarlas a los bordes.'
Inter-Ajuste $subW 330 'w_nosnapassist' 'Sin sugerencia de acomodo' 'No sugiere llenar el resto de la pantalla con otras ventanas.'
Inter-Ajuste $subW 396 'w_nosnaplayout' 'Sin diseños de acomodo' 'Saca los diseños que aparecen al pasar por el botón de maximizar.'
Opcion-Reg $subW 462 'Combinar botones de la barra' 'Cuando hay varias ventanas de un programa, cómo se juntan en la barra.' 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarGlomLevel' 'DWord' @(@{T='Siempre';V=0}, @{T='Al llenarse';V=1}, @{T='Nunca';V=2}) $true
Opcion-Reg $subW 558 'Buscador de la barra' 'Cómo se ve el buscador al lado de Inicio.' 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'SearchboxTaskbarMode' 'DWord' @(@{T='Oculto';V=0}, @{T='Ícono';V=1}, @{T='Ícono y texto';V=3}, @{T='Caja';V=2}) $true

# --- pestaña Explorador ---
$subW = $pestWin.Paneles['Explorador']
Grid-On $subW
Inter-Ajuste $subW 0 'w_ext' 'Mostrar extensiones de archivos' 'Ves el final de los archivos (.jpg, .pdf, .exe): más seguro contra engaños.'
Inter-Ajuste $subW 66 'w_ocultos' 'Mostrar archivos ocultos' 'El Explorador muestra los archivos y carpetas ocultos.'
Inter-Ajuste $subW 132 'w_home' 'Sin "Inicio" en el Explorador' 'Saca la sección Inicio del panel izquierdo del Explorador.'
Inter-Ajuste $subW 198 'w_gallery' 'Sin "Galería" en el Explorador' 'Saca la Galería del panel izquierdo del Explorador.'
Inter-Ajuste $subW 264 'w_onedrive' 'Sin OneDrive en el Explorador' 'Saca el acceso a OneDrive del panel izquierdo (no lo desinstala).'
Inter-Ajuste $subW 330 'w_preload' 'Explorador sin precargar' 'Windows no deja el Explorador cargado de antemano (ahorra memoria).'
Inter-Ajuste $subW 396 'w_brave' 'Brave sin extras' 'Saca funciones de más del navegador Brave (si lo tenés).'
Opcion-Reg $subW 462 'Al abrir el Explorador' 'En qué carpeta abre cuando tocás el ícono del Explorador.' 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'LaunchTo' 'DWord' @(@{T='Inicio';V=2}, @{T='Este equipo';V=1}, @{T='Descargas';V=3}) $false
Opcion-Reg $subW 558 'Letras de unidad (C:, D:)' 'Dónde se muestra la letra de cada disco.' 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer' 'ShowDriveLettersFirst' 'DWord' @(@{T='Después';V=0}, @{T='Antes';V=4}, @{T='Ocultas';V=2}) $false
Opcion-Reg $subW 654 'Alt+Tab muestra' 'Cuántas pestañas del navegador aparecen al hacer Alt+Tab.' 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'MultiTaskingAltTabFilter' 'DWord' @(@{T='Solo ventanas';V=3}, @{T='3';V=2}, @{T='5';V=1}, @{T='20';V=0}) $false

# --- pestaña Sistema ---
$subW = $pestWin.Paneles['Sistema']
Grid-On $subW
Inter-Ajuste $subW 0 'w_menuclasico' 'Menú clic derecho clásico (completo)' 'Vuelve el menú del botón derecho de Windows 10, sin "Mostrar más opciones".'
Inter-Ajuste $subW 66 'w_storagesense' 'Sensor de almacenamiento apagado' 'Windows no borra archivos solo para liberar espacio.'
Inter-Ajuste $subW 132 'w_startupdelay' 'Programas de inicio sin demora' 'Los programas de inicio arrancan sin la espera que mete Windows.'
Inter-Ajuste $subW 198 'w_lockscreen' 'Sin pantalla de bloqueo' 'Al prender, va directo a la clave sin la pantalla previa.'
Inter-Ajuste $subW 264 'w_standbynet' 'Sin internet en suspensión' 'La PC no usa internet mientras está suspendida (ahorra batería).'
Inter-Ajuste $subW 330 'w_gamebar' 'Game Bar: menos intromisión' 'Evita que el control abra la Game Bar y corta sus avisos. Para que NO abra con Win+G, sacá la app "Barra de juegos de Xbox" en Herramientas > Apps de Windows.'

# --- pestaña Updates ---
$subW = $pestWin.Paneles['Updates']
Grid-On $subW
Agregar-Nota $subW 0 'Esto toca cómo se actualiza Windows y algo de seguridad. Para el día a día va bien; si dudás, dejalos como están. Todo es reversible.' 44
Inter-Ajuste $subW 52 'w_updasap' 'No instalar updates apenas salen' 'Windows espera un poco antes de instalar actualizaciones nuevas.'
Inter-Ajuste $subW 118 'w_noreboot' 'No reiniciar solo por updates' 'Windows no reinicia la PC por su cuenta mientras la estás usando.'
Inter-Ajuste $subW 184 'w_nodrivers' 'Windows Update sin drivers' 'Windows no baja drivers nuevos automáticamente (los ponés vos).'
Inter-Ajuste $subW 250 'w_noautoapp' 'Sin apps de fabricante automáticas' 'Windows no instala solo las apps que sugiere el fabricante.'
Inter-Ajuste $subW 316 'w_bitlocker' 'Sin cifrado automático BitLocker' 'Evita que Windows cifre el disco solo. OJO: baja algo de seguridad.'


$sSeg = Nueva-Seccion 'Seguridad' 'Seguridad y privacidad' 'Revisá que la PC esté protegida y que Windows no mande tus datos.'
$pestSeg = New-Pestanas $sSeg 70 @('Revisión', 'Privacidad')
$sub = $pestSeg.Paneles['Revisión']
$btnRevisar = New-Boton 'Revisar ahora' 200 44 $true
$btnRevisar.Location = New-Object System.Drawing.Point(0, 0)
$sub.Controls.Add((Reg $btnRevisar 'h0'))
$btnAnalizar = New-Boton 'Analizar con el antivirus' 200 44
$btnAnalizar.Location = New-Object System.Drawing.Point(0, 0)
$sub.Controls.Add((Reg $btnAnalizar 'h1'))
$listaSeg = New-ListaLinda $false 48 $fNormal 'Tocá "Revisar ahora" para ver si tu PC está bien protegida.'
$listaSeg.Location = New-Object System.Drawing.Point(0, 54)
$sub.Controls.Add((Reg $listaSeg 'full' 0 56))
$btnAbrirSeg = New-Boton 'Abrir Seguridad de Windows' 200 44
$sub.Controls.Add((Reg $btnAbrirSeg 'h0' 46))
$btnAbrirWU = New-Boton 'Buscar actualizaciones de Windows' 200 44
$sub.Controls.Add((Reg $btnAbrirWU 'h1' 46))
$sub = $pestSeg.Paneles['Privacidad']
$script:GridIcono = 'seguridad'; Grid-On $sub
Inter-Ajuste $sub 0 'telemetria' 'Envío de datos al mínimo' 'Windows manda lo mínimo posible de cómo usás la PC.'
Inter-Ajuste $sub 66 'anuncios' 'Publicidad personalizada apagada' 'Las apps no te muestran anuncios según lo que hacés.'
Inter-Ajuste $sub 132 'sugerencias' 'Sin sugerencias ni anuncios de Windows' 'Sin "recomendaciones" ni apps que se instalan solas.'
Inter-Ajuste $sub 198 'actividad' 'Historial de actividad apagado' 'Windows no guarda la lista de lo que hacés.'
Inter-Ajuste $sub 264 'busquedaweb' 'Búsqueda sin internet en el menú Inicio' 'Buscar solo busca en tu PC: más rápido y privado.'
Agregar-Nota $sub 334 'Todo se puede volver atrás tocando el interruptor o desde Resumen > "Cambios activos".' 22

# ==========================================================
#   SECCIÓN: Herramientas
# ==========================================================
$sHer = Nueva-Seccion 'Herramientas' 'Herramientas' 'Reparar, revisar y mantener tus programas al día.'
$pestHer = New-Pestanas $sHer 70 @('Útiles', 'Programas', 'Actualizar', 'Apps de Windows')
$sub = $pestHer.Paneles['Útiles']
$script:GridIcono = 'config'; Grid-On $sub 0 116
$null = Agregar-Fila $sub 0 'Punto de restauración' 'Guarda una "foto" de Windows para volver atrás si algo sale mal.' $tPunto
$btnReparar = Agregar-Fila $sub 92 'Reparar Windows' 'Busca y arregla archivos de Windows dañados. Tarda de 10 a 30 minutos.'
$null = Agregar-Fila $sub 184 'Salud de los discos' 'Si están bien, su temperatura y cuánto se gastaron.' $tDiscos
$null = Agregar-Fila $sub 276 'Informe de la PC' 'Un resumen con todos los datos de la PC. Para venderla o llevarla a arreglar.' $tInformePC
$null = Agregar-Fila $sub 368 'Reiniciar el escritorio' 'Si la barra de tareas o el escritorio se trabaron, los vuelve a abrir.' $tReiniciarExplorador
$null = Agregar-Fila $sub 460 'Informe de batería' 'Solo notebooks: cuánto carga la batería comparado con cuando era nueva.' $tBateriaPC
$aProg = Armar-PestanaApps $pestHer.Paneles['Programas'] 'Los programas que más ocupan aparecen arriba. Al desinstalar se abre el desinstalador de cada programa: seguí sus pasos.' @(@{ Texto = 'Todos'; Valor = '' }, @{ Texto = 'Pesados (+1 GB)'; Valor = 'pesado' }, @{ Texto = 'Instalados hace +1 año'; Valor = 'viejo' }) 'Desinstalar marcados' 'Abrir "Aplicaciones" de Windows' 'Tocá "Actualizar lista" para ver tus programas.'
$aAct = Armar-PestanaApps $pestHer.Paneles['Actualizar'] 'Programas que tienen una versión nueva. Actualizar los hace más seguros y a veces más rápidos.' @(@{ Texto = 'Todos'; Valor = '' }) 'Actualizar marcados' 'Marcar todos y actualizar' 'Tocá "Actualizar lista" para buscar (tarda un minuto).'
Estilo-Boton $aAct.Si $true
$aAppsWin = Armar-PestanaApps $pestHer.Paneles['Apps de Windows'] 'Apps que vienen con Windows y casi nadie usa. Quitarlas libera espacio y procesos. Si alguna te hace falta, se vuelve a instalar gratis desde la Microsoft Store.' @(@{ Texto = 'Todas'; Valor = '' }) 'Quitar las marcadas' 'Abrir la Microsoft Store' 'Tocá "Actualizar lista".'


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
$cardColor.Controls.Add((New-Texto 'Apariencia: elegí el color' 24 20 620 28 $fSub $cTexto))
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



# ==========================================================
#   Datos guardados en la PC (nunca se pierden: copia de seguridad en cada guardado)
# ==========================================================
$RutaDatos = [System.IO.Path]::Combine($CarpetaDatos, 'datos.json')
$script:Datos = @{
    Tema = 'Azul'; Historial = (New-Object System.Collections.ArrayList); Juegos = (New-Object System.Collections.ArrayList)
    Habitos = (New-Object System.Collections.ArrayList); Diario = @{}; Uso = @{}; Pausas = @{}; Pomodoros = @{}; Pruebas = (New-Object System.Collections.ArrayList); Clave = $null
    Sitios = @('youtube.com', 'facebook.com', 'instagram.com', 'tiktok.com', 'x.com', 'reddit.com', 'twitch.tv', 'netflix.com')
}
function A-Hash($x) {
    if ($null -eq $x) { return $null }
    if ($x -is [System.Management.Automation.PSCustomObject]) { $h = @{}; foreach ($p in $x.PSObject.Properties) { $h[$p.Name] = A-Hash $p.Value }; return $h }
    if ($x -is [System.Collections.IEnumerable] -and -not ($x -is [string])) { $l = New-Object System.Collections.ArrayList; foreach ($i in $x) { [void]$l.Add((A-Hash $i)) }; return , $l }
    return $x
}
function Cargar-Datos {
    if (-not (Test-Path -LiteralPath $RutaDatos)) { return }
    try {
        $j = A-Hash ([System.IO.File]::ReadAllText($RutaDatos, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
        foreach ($k in @($j.Keys)) { if ($null -ne $j[$k]) { $script:Datos[$k] = $j[$k] } }
        foreach ($k in 'Historial', 'Juegos', 'Habitos', 'Pruebas') { if (-not ($script:Datos[$k] -is [System.Collections.ArrayList])) { $l = New-Object System.Collections.ArrayList; foreach ($i in @($script:Datos[$k])) { if ($null -ne $i) { [void]$l.Add($i) } }; $script:Datos[$k] = $l } }
        foreach ($k in 'Diario', 'Uso', 'Pausas', 'Pomodoros') { if (-not ($script:Datos[$k] -is [hashtable])) { $script:Datos[$k] = @{} } }
        foreach ($h in $script:Datos.Habitos) { if (-not ($h.Dias -is [System.Collections.ArrayList])) { $l = New-Object System.Collections.ArrayList; foreach ($d in @($h.Dias)) { if ($d) { [void]$l.Add([string]$d) } }; $h.Dias = $l } }
    } catch {
        try { Copy-Item -LiteralPath $RutaDatos -Destination ($RutaDatos + '.danado-' + (Get-Date -Format 'yyyyMMdd-HHmmss')) -Force } catch {}
        Log 'Ojo: no se pudieron leer tus datos guardados. Se guardó una copia aparte para no perderlos.'
    }
}
function Guardar-Datos {
    try {
        $json = ConvertTo-Json -InputObject $script:Datos -Depth 8
        $tmp = $RutaDatos + '.tmp'
        [System.IO.File]::WriteAllText($tmp, $json, (New-Object System.Text.UTF8Encoding($false)))
        if (Test-Path -LiteralPath $RutaDatos) { Copy-Item -LiteralPath $RutaDatos -Destination ($RutaDatos + '.bak') -Force }
        Move-Item -LiteralPath $tmp -Destination $RutaDatos -Force
    } catch { Log ('Ojo: no se pudieron guardar los datos: ' + $_.Exception.Message) }
}
function Hoy { return (Get-Date).ToString('yyyy-MM-dd') }

# ==========================================================
#   Tareas en segundo plano
# ==========================================================
$script:SeccionActual = $null
function Mostrar-Seccion([string]$nombre) {
    Cerrar-Menu
    $script:SeccionActual = $nombre
    foreach ($k in $secciones.Keys) { $secciones[$k].Visible = ($k -eq $nombre) }
    if ($script:btnInicioFijo) { $script:btnInicioFijo.Invalidate() }
    Ajustar-Derecha
    foreach ($k in $botonesMenu.Keys) {
        $m = $botonesMenu[$k]
        if ($k -eq $nombre) { $m.T.ForeColor = $cTexto; $m.I.ForeColor = $cAcentoSuave } else { $m.T.ForeColor = $cTexto2; $m.I.ForeColor = $cTexto2 }
        $m.P.Invalidate()
        if ($m.P2) {
            if ($k -eq $nombre) { $m.T2.ForeColor = $cTexto; $m.I2.ForeColor = $cAcentoSuave } else { $m.T2.ForeColor = $cTexto2; $m.I2.ForeColor = $cTexto2 }
            $m.P2.Invalidate()
        }
    }
    Aplicar-Layout
    switch ($nombre) {
        'Inicio' { Lay-Inicio; Llenar-Estado; Llenar-Historial }
        'Rendimiento' { Auto-Cargar $pestVel.Actual }
        'Limpieza' { Auto-Cargar $pestLim.Actual }
        'Juegos' { Auto-Cargar $pestGam.Actual }
        'Internet' { Auto-Cargar $pestNet.Actual }
        'Productividad' { Llenar-Sitios }
        'Bienestar' { Auto-Cargar $pestDes.Actual }
        'Herramientas' { Auto-Cargar $pestHer.Actual }
        'Seguridad' { Auto-Cargar $pestSeg.Actual }
    }
    # Dejar a la vista en el menú la sección actual (así siempre encontrás Resumen)
    $vis = $menuBox.ClientSize.Height
    if ($vis -gt 10) {
        if ($nombre -eq 'Inicio') { Menu-Scroll -9999 }
        else {
            foreach ($mi in $script:menuItems) {
                if ($mi.C.Tag -eq $nombre) {
                    $top = $mi.Y - $script:menuOff
                    if ($top -lt 30) { Menu-Scroll ($top - 30) }
                    elseif ($top + 44 -gt $vis) { Menu-Scroll ($top + 44 - $vis) }
                    break
                }
            }
        }
    }
}

# Ir a una sección (y a una pestaña puntual), usado por los gráficos del tablero
function Ir-A([string]$sec, [string]$tab, [string]$metric) {
    if ($metric -and $script:gaugeRend) {
        $script:gaugeRendMetric = $metric
        if ($metric -eq 'cpu') { $script:gaugeRend.Tag.Tit = 'PROCESADOR (en vivo)'; $script:gaugeRend.Tag.Col = $cVerde }
        else { $script:gaugeRend.Tag.Tit = 'MEMORIA (en vivo)'; $script:gaugeRend.Tag.Col = $cViol }
    }
    Mostrar-Seccion $sec
    if ($tab) {
        $p = $null
        switch ($sec) {
            'Rendimiento' { $p = $pestVel }
            'Limpieza' { $p = $pestLim }
            'Juegos' { $p = $pestGam }
            'Internet' { $p = $pestNet }
            'Herramientas' { $p = $pestHer }
        }
        if ($p) { Pestana-Mostrar $p $tab }
    }
    if ($Sync.EstadoVivo) { Actualizar-Gauges $Sync.EstadoVivo }
}

$script:Tarea = $null
$script:AlTerminar = $null
$script:InicioTarea = [DateTime]::Now
function Iniciar-Tarea([scriptblock]$trabajo, $argumento = $null, [scriptblock]$alTerminar = $null) {
    if ($Sync.Ocupado) { Mostrar-Aviso 'Esperá a que termine lo que se está haciendo ahora.'; return $false }
    $Sync.Ocupado = $true
    $Sync.Progreso = 0
    $Sync.Paso = 'Empezando...'
    $Sync.Datos = $null
    $script:InicioTarea = [DateTime]::Now
    $rs = [runspacefactory]::CreateRunspace()
    $rs.ApartmentState = 'STA'
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Sync', $Sync)
    $rs.SessionStateProxy.SetVariable('Arg', $argumento)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $null = $ps.AddScript($Ayudantes.ToString() + "`n" + $Comunes.ToString() + "`n" + $trabajo.ToString())
    $script:Tarea = @{ PS = $ps; RS = $rs; H = $ps.BeginInvoke() }
    $script:AlTerminar = $alTerminar
    $lblTrabajo.Text = 'Trabajando... no apagues la PC'
    Ajustar-Derecha   # mostrar el panel de progreso mientras corre
    return $true
}

$script:Refresco = $null
function Iniciar-Refresco {
    if ($script:Refresco) { return }
    $rs = [runspacefactory]::CreateRunspace()
    $rs.Open()
    $rs.SessionStateProxy.SetVariable('Sync', $Sync)
    $ps = [powershell]::Create()
    $ps.Runspace = $rs
    $null = $ps.AddScript($Ayudantes.ToString() + "`n" + $Comunes.ToString() + "`n" + $tRefresco.ToString())
    $script:Refresco = @{ PS = $ps; RS = $rs; H = $ps.BeginInvoke() }
}

function Formato-Duracion([double]$seg) {
    $t = [TimeSpan]::FromSeconds($seg)
    if ($t.TotalDays -ge 1) { return ([string][int][Math]::Floor($t.TotalDays) + ' d ' + $t.Hours + ' h') }
    if ($t.TotalHours -ge 1) { return ([string]$t.Hours + ' h ' + $t.Minutes + ' min') }
    return ([string][int][Math]::Max(1, $t.Minutes) + ' min')
}

# ==========================================================
#   Estado en vivo
# ==========================================================
$Donde = @{
    energia = 'Rendimiento > Ajustes'; visual = 'Rendimiento > Ajustes'; transp = 'Rendimiento > Ajustes'; fondoapps = 'Rendimiento > Ajustes'; inicio = 'Rendimiento > Ajustes'
    gamemode = 'Juegos > Modo gaming'; dvr = 'Juegos > Modo gaming'; mouse = 'Juegos > Modo gaming'
    hags = 'Juegos > Gráficos'; ventana = 'Juegos > Gráficos'; pantallacompleta = 'Juegos > Gráficos'; vbs = 'Juegos > Gráficos'
    nagle = 'Juegos > Ajuste fino'; mmcss = 'Juegos > Ajuste fino'; red = 'Juegos > Ajuste fino'; timer = 'Juegos > Ajuste fino'; usb = 'Juegos > Ajuste fino'; redahorro = 'Juegos > Ajuste fino'; entrega = 'Juegos > Ajuste fino'; edge = 'Rendimiento > Ajustes'; widgets = 'Rendimiento > Ajustes'
    respuesta = 'Rendimiento > Ajuste fino'; nucleos = 'Rendimiento > Ajuste fino'; throttling = 'Rendimiento > Ajuste fino'; menus = 'Rendimiento > Ajuste fino'; arranqueapps = 'Rendimiento > Ajuste fino'; cierre = 'Rendimiento > Ajuste fino'
    toast = 'Productividad > Escritorio y atajos'; clip = 'Productividad > Escritorio y atajos'; dns = 'Internet > DNS'; bloqueo = 'Internet > Bloquear webs'; conc = 'Productividad > Concentración'
    servicios = 'Rendimiento > Servicios'; autolimpieza = 'Limpieza > Limpiar'; doh = 'Internet > Bloquear webs'
    telemetria = 'Seguridad > Privacidad'; anuncios = 'Seguridad > Privacidad'; sugerencias = 'Seguridad > Privacidad'; actividad = 'Seguridad > Privacidad'; busquedaweb = 'Seguridad > Privacidad'
}
$script:FirmaCambios = $null
function Llenar-Estado {
    $d = $Sync.EstadoVivo
    if (-not $d) { return }
    Llenar-Inicio $d
    Actualizar-Gauges $d
    Marcar-Opciones
    if ($null -ne $d.CPU) { $tarjetas['Procesador'].Text = [string]$d.CPU + '% en uso' }
    if ($d.MEMTOTAL) { $tarjetas['Memoria libre'].Text = (Tamano $d.MEMLIBRE) }
    if ($d.DISCO) { $tarjetas['Disco C libre'].Text = (Tamano $d.DISCO) }
    if ($d.UP) { $tarjetas['Prendida hace'].Text = (Formato-Duracion $d.UP) }
    if ($d.MEMTOTAL) { $lblModelo.Text = $env:COMPUTERNAME + '  -  ' + [Math]::Round($d.MEMTOTAL / 1GB) + ' GB de RAM' }
    $lblActualizado.Text = 'Actualizado ' + (Get-Date -Format 'HH:mm:ss')
    foreach ($k in 'energia', 'visual', 'transp', 'fondoapps', 'gamemode', 'dvr', 'mouse', 'hags', 'ventana', 'nagle', 'toast', 'clip', 'inicio', 'telemetria', 'anuncios', 'sugerencias', 'actividad', 'busquedaweb', 'autolimpieza', 'respuesta', 'nucleos', 'throttling', 'menus', 'arranqueapps', 'cierre', 'mmcss', 'red', 'timer', 'pantallacompleta', 'vbs', 'usb', 'redahorro', 'entrega', 'edge', 'widgets', 'w_defender', 'w_ubic', 'w_finddev', 'w_tipsbloqueo', 'w_ads365', 'w_homeconfig', 'w_recall', 'w_aisvc', 'w_officecop', 'w_paintai', 'w_notepadai', 'w_edgeai', 'w_chromeai', 'w_bing', 'w_cloudsearch', 'w_storesug', 'w_webview', 'w_startrec', 'w_startphone', 'w_startuser', 'w_tbizq', 'w_taskview', 'w_endtask', 'w_lastactive', 'w_ext', 'w_ocultos', 'w_home', 'w_gallery', 'w_onedrive', 'w_preload', 'w_menuclasico', 'w_storagesense', 'w_startupdelay', 'w_lockscreen', 'w_standbynet', 'w_gamebar', 'w_updasap', 'w_noreboot', 'w_nodrivers', 'w_noautoapp', 'w_bitlocker', 'w_nosnap', 'w_nosnapassist', 'w_nosnaplayout', 'w_altab', 'w_brave') { Poner-Interruptor $k ([bool]$d[$k]) }
    Poner-Interruptor 'liviano' ([bool]($d.energia -and $d.visual -and $d.transp -and $d.fondoapps))
    foreach ($k in @($botonesDns.Keys)) { Estilo-Boton $botonesDns[$k] ($k -eq [string]$d.DNS -or ($k -eq '' -and -not (@($d.CAMBIOS) -contains 'dns'))) }
    # Cambios activos
    $lista = @()
    foreach ($k in @($d.CAMBIOS)) {
        if ($NombresAjustes.ContainsKey($k)) { $lista += , @{ K = $k; T = $NombresAjustes[$k] } }
        elseif ($k -eq 'dns') { $lista += , @{ K = 'dns'; T = ('DNS cambiado (' + $d.DNS + ')') } }
        elseif ($k -eq 'servicios') { $lista += , @{ K = 'servicios'; T = ([string]$d.SERV + ' servicios de Windows apagados') } }
    }
    if ([int]$d.BLOQ -gt 0) { $lista += , @{ K = 'bloqueo'; T = ([string]$d.BLOQ + ' páginas bloqueadas') } }
    if ($d.CONC) { $lista += , @{ K = 'conc'; T = 'Concentración activa' } }
    if ($d.autolimpieza) { $lista += , @{ K = 'autolimpieza'; T = 'Limpieza automática semanal' } }
    $firma = ($lista | ForEach-Object { $_.K + $_.T }) -join '|'
    if ($firma -ne $script:FirmaCambios) {
        $script:FirmaCambios = $firma
        $marcadas = @{}
        foreach ($it in $listaCambios.Tag.Items) { if ($it.M) { $marcadas[$it.D.K] = 1 } }
        $items = @()
        foreach ($c in $lista) { $items += , @{ T = ($c.T + '   ·   ' + $Donde[$c.K]); E = 'Activo'; C = $cAcentoSuave; M = $marcadas.ContainsKey($c.K); D = @{ K = $c.K } } }
        Lista-Poner $listaCambios $items
        if ($items.Count -gt 0) { Pestana-Texto $pestInicio 'Cambios activos' ('Cambios activos (' + $items.Count + ')') } else { Pestana-Texto $pestInicio 'Cambios activos' 'Cambios activos' }
    }
    if (-not $d.CONC -and $script:ConcActiva) { Conc-Terminada }
}

# ==========================================================
#   Historial
# ==========================================================
function Registrar-Historial {
    $d = $Sync.Datos
    if (-not ($d -is [hashtable]) -or -not $d.Tipo) { return }
    [void]$script:Datos.Historial.Add(@{ Fecha = (Get-Date).ToString('o'); Tipo = [string]$d.Tipo; Espacio = [double]$d.Liberado })
    Guardar-Datos
    Llenar-Historial
}
function Llenar-Historial {
    $items = @(); [double]$total = 0; $n = 0
    for ($i = $script:Datos.Historial.Count - 1; $i -ge 0; $i--) {
        $h = $script:Datos.Historial[$i]
        $f = ''; try { $f = ([DateTime]::Parse([string]$h.Fecha, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)).ToLocalTime().ToString('dd/MM/yyyy HH:mm') } catch {}
        $e = ''; $c = $cTexto2
        if ([double]$h.Espacio -ge 1MB) { $e = '+' + (Tamano ([double]$h.Espacio)) + ' libres'; $c = $cVerde; $total += [double]$h.Espacio }
        if ($h.Tipo -eq 'Optimización completa') { $n++ }
        $items += , @{ T = ($f + '   ·   ' + $h.Tipo); E = $e; C = $c }
    }
    Lista-Poner $listaHist $items
    if ($items.Count -eq 0) { $lblTotales.Text = 'Todavía no hay nada guardado.' }
    else { $lblTotales.Text = 'En total liberaste ' + (Tamano $total) + " de espacio.`n" + $n + ' optimizaciones completas.' }
}

# ==========================================================
#   Listas
# ==========================================================
function Auto-Cargar([string]$n) {
    if ($Sync.Ocupado) { return }
    switch ($n) {
        'Abierto ahora' { Cargar-Proc }
        'Arranque' { if ($aArr.Lista.Tag.Items.Count -eq 0) { Cargar-Arr } }
        'Mis juegos' { Cargar-Juegos }
        'Servicios' { if ($aServ.Lista.Tag.Items.Count -eq 0) { Cargar-Serv } }
        'Apps de Windows' { if ($aAppsWin.Lista.Tag.Items.Count -eq 0) { Cargar-AppsWin } }
        'Bloquear webs' { Cargar-Bloqueo }
        'Programas' { if ($aProg.Lista.Tag.Items.Count -eq 0) { Cargar-Prog } }
        'Hábitos' { Llenar-Habitos }
        'Uso de la PC' { Llenar-Uso }
        'Diario' { Mostrar-Dia }
        'Pausas' { foreach ($k in $Pausas.Keys) { Poner-Interruptor $k ([bool]$script:Datos.Pausas[$k]) } }
    }
}
foreach ($p in @($pestVel, $pestLim, $pestGam, $pestNet, $pestDes, $pestHer, $pestProd, $pestSeg)) { $p.AlCambiar = { param($n) Auto-Cargar $n } }
$pestInicio.AlCambiar = { param($n) Ajustar-Derecha; if ($n -eq 'Historial') { Llenar-Historial }; if ($n -eq 'Puntaje') { Llenar-Pruebas }; if ($n -eq 'Estado') { Lay-Inicio; Llenar-Estado } }

# --- Qué está abierto ---
function Cargar-Proc { $null = Iniciar-Tarea $tProcesos $null { Llenar-Proc } }
function Llenar-Proc {
    $items = @(); $apps = 0; [double]$tot = 0
    foreach ($g in @($Sync.Datos)) {
        if (-not $g) { continue }
        $tot += $g.Mem
        $nom = $g.Desc; if (-not $nom) { $nom = $g.N }
        $mb = $g.Mem / 1MB
        if ($mb -ge 800) { $c = $cRojo } elseif ($mb -ge 300) { $c = $cAmarillo } else { $c = $cTexto2 }
        $q = ''; $inf = Info-Programa $g.N '' ([string]$g.Ruta); if ($inf) { $q = $inf.C }
        $txt = $nom
        if ($g.Cpu -ge 1) { $txt += '   ·   procesador ' + [int]$g.Cpu + '%' }
        if ($g.Sis) { $items += , @{ T = ($txt + '   ·   Sistema'); S = $q; TC = $cTexto2; E = (Tamano $g.Mem); C = $c; G = 'sis'; M = $false; D = @{ N = $g.N; T = $nom; Sis = $true } } }
        else { $items += , @{ T = $txt; S = $q; E = (Tamano $g.Mem); C = $c; G = 'app'; M = $false; D = @{ N = $g.N; T = $nom } }; $apps++ }
    }
    Lista-Poner $aProc.Lista $items
    Segmentos-Textos $aProc.Filtro @{ '' = ('Todo (' + $items.Count + ')'); 'app' = ('Programas (' + $apps + ')'); 'sis' = ('Sistema (' + ($items.Count - $apps) + ')') }
    $d = $Sync.EstadoVivo
    if ($d -and $d.MEMTOTAL) { $lblMemUso.Text = 'En uso: ' + (Tamano ($d.MEMTOTAL - $d.MEMLIBRE)) + ' de ' + (Tamano $d.MEMTOTAL) }
}
$aProc.Actualizar.Add_Click({ Cargar-Proc })
$aProc.Si.Add_Click({
    $sel = @(Lista-Marcadas $aProc.Lista)
    $ok = @($sel | Where-Object { -not $_.Sis })
    if ($ok.Count -eq 0) { Mostrar-Aviso 'Marcá programas para cerrar (los que no dicen "Sistema").'; return }
    $script:SelProc = $ok
    Mostrar-Confirmacion ('Se van a cerrar ' + $ok.Count + ' programas.' + "`n`n" + 'Si tenés algo sin guardar en ellos, se pierde. Guardalo antes.') 'Sí, cerrar' { $null = Iniciar-Tarea $tCerrarProcesos $script:SelProc { Cargar-Proc } }
})

# --- Arranque ---
function Cargar-Arr { $null = Iniciar-Tarea $tArranque $null { Llenar-Arr } }
function Llenar-Arr {
    $items = @(); $on = 0
    foreach ($a in @($Sync.Datos)) {
        if (-not $a) { continue }
        $exe = ''; $q = ''
        if ($a.Cmd -match '([^\\"]+\.exe)') { $exe = '   ·   ' + $matches[1]; $inf = Info-Programa ($matches[1] -replace '\.exe$', ''); if ($inf) { $q = $inf.C } }
        if ($a.On) { $e = 'Activo'; $c = $cAmarillo; $g = 'on'; $on++ } else { $e = 'Sacado'; $c = $cVerde; $g = 'off' }
        $items += , @{ T = ($a.N + $exe); S = $q; E = $e; C = $c; G = $g; M = $false; D = $a }
    }
    Lista-Poner $aArr.Lista $items
    Segmentos-Textos $aArr.Filtro @{ '' = ('Todos (' + $items.Count + ')'); 'on' = ('Activos (' + $on + ')'); 'off' = ('Sacados (' + ($items.Count - $on) + ')') }
}
$aArr.Actualizar.Add_Click({ Cargar-Arr })
$aArr.Si.Add_Click({
    $sel = Lista-Marcadas $aArr.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista lo que quieras sacar del arranque.'; return }
    $null = Iniciar-Tarea $tArranqueCambiar @{ Items = $sel; On = $false } { Cargar-Arr }
})
$aArr.No.Add_Click({
    $sel = Lista-Marcadas $aArr.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista lo que quieras volver a activar.'; return }
    $null = Iniciar-Tarea $tArranqueCambiar @{ Items = $sel; On = $true } { Cargar-Arr }
})

# --- Limpieza ---
function Cargar-Lim { $null = Iniciar-Tarea $tEscanearLimpieza $null { Llenar-Lim } }
function Llenar-Lim {
    $items = @(); [double]$tot = 0
    foreach ($c in @($Sync.Datos)) {
        if (-not $c) { continue }
        $e = '—'; $col = $cTexto2
        if ($c.B -ge 0) { $e = Tamano $c.B; if ($c.B -ge 500MB) { $col = $cAmarillo }; if ($c.M) { $tot += $c.B } }
        $g = ''; if ($c.M) { $g = 'rec' }
        $items += , @{ T = $c.N; E = $e; C = $col; G = $g; M = [bool]$c.M; D = @{ K = $c.K; N = $c.N } }
    }
    $aLim.Lista.Tag.Vacio = 'No hay nada para limpiar.'
    Lista-Poner $aLim.Lista $items
    Segmentos-Textos $aLim.Filtro @{ '' = 'Todo'; 'rec' = ('Recomendado (' + (Tamano $tot) + ')') }
}
$aLim.Actualizar.Add_Click({ Cargar-Lim })
$aLim.No.Add_Click({ Cargar-Lim })
$aLim.Si.Add_Click({
    $sel = Lista-Marcadas $aLim.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá qué querés limpiar.'; return }
    $script:SelLim = @($sel | ForEach-Object { $_.K })
    if ($script:SelLim -contains 'papelera') {
        Mostrar-Confirmacion ('Marcaste la papelera de reciclaje.' + "`n`n" + 'Lo que está en la papelera se borra para siempre. ¿Seguro?') 'Sí, limpiar' { $null = Iniciar-Tarea $tLimpiar $script:SelLim { Cargar-Lim } }
    } else { $null = Iniciar-Tarea $tLimpiar $script:SelLim { Cargar-Lim } }
})

function Cargar-Grandes { $null = Iniciar-Tarea $tBuscarGrandes $null { Llenar-Grandes } }
function Llenar-Grandes {
    $items = @(); $gr = 0
    foreach ($a in @($Sync.Datos)) {
        if (-not $a) { continue }
        $carp = [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($a.R))
        $txt = [System.IO.Path]::GetFileName($a.R) + '   ·   ' + $carp
        if ($a.G -eq 'vieja') { $txt += '   ·   de ' + $a.F.ToString('dd/MM/yyyy') }
        if ($a.G -eq 'grande') { $gr++ }
        $items += , @{ T = $txt; E = (Tamano $a.B); C = $(if ($a.B -ge 2GB) { $cRojo } else { $cAmarillo }); G = $a.G; M = $false; D = $a }
    }
    $aGrandes.Lista.Tag.Vacio = 'No se encontraron archivos muy grandes ni descargas viejas. ¡Bien!'
    Lista-Poner $aGrandes.Lista $items
    Segmentos-Textos $aGrandes.Filtro @{ '' = ('Todos (' + $items.Count + ')'); 'grande' = ('Grandes (' + $gr + ')'); 'vieja' = ('Descargas viejas (' + ($items.Count - $gr) + ')') }
}
$aGrandes.Actualizar.Add_Click({ Cargar-Grandes })
$aGrandes.Si.Add_Click({
    $sel = Lista-Marcadas $aGrandes.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá los archivos que quieras mandar a la papelera.'; return }
    $script:SelGr = $sel
    Mostrar-Confirmacion ('Se van a mandar ' + $sel.Count + ' archivos a la papelera.' + "`n`n" + 'Si te arrepentís, los podés recuperar desde la papelera.') 'Sí, a la papelera' { $null = Iniciar-Tarea $tPapeleraArchivos $script:SelGr { Cargar-Grandes } }
})
$aGrandes.No.Add_Click({
    $sel = Lista-Marcadas $aGrandes.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá un archivo para ver dónde está.'; return }
    Start-Process explorer.exe -ArgumentList ('/select,"' + $sel[0].R + '"')
})

# --- Gaming ---
$btnGamingSi.Add_Click({ $null = Iniciar-Tarea $tModoGaming 'on' })
$btnGamingNo.Add_Click({ $null = Iniciar-Tarea $tModoGaming 'off' })
$script:CacheIco = @{}
function Icono-Archivo([string]$ruta) {
    if ($script:CacheIco.ContainsKey($ruta)) { return $script:CacheIco[$ruta] }
    $bmp = $null
    try { $i = [System.Drawing.Icon]::ExtractAssociatedIcon($ruta); if ($i) { $bmp = $i.ToBitmap(); $i.Dispose() } } catch {}
    $script:CacheIco[$ruta] = $bmp
    return $bmp
}
# Carpeta del juego (para no tener el mismo juego dos veces)
function Clave-Juego([string]$ruta) {
    $r = [string]$ruta
    $m = [regex]::Match($r, '(?i)^(.*?\\steamapps\\common\\[^\\]+)')
    if ($m.Success) { return $m.Groups[1].Value.ToLower() }
    $m = [regex]::Match($r, '(?i)^(.*?\\(Epic Games|Riot Games)\\[^\\]+)')
    if ($m.Success) { return $m.Groups[1].Value.ToLower() }
    return $r.ToLower()
}
function Nombre-Juego([string]$ruta) {
    $m = [regex]::Match($ruta, '(?i)\\(steamapps\\common|Epic Games|Riot Games)\\([^\\]+)')
    if ($m.Success) { return $m.Groups[2].Value }
    $n = [System.IO.Path]::GetFileNameWithoutExtension($ruta)
    if ($n.Length -le 4) { $p = [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($ruta)); if ($p) { return $p } }
    return $n
}
# Si el mismo juego quedó dos veces, se deja el .exe real (el que está más adentro de la carpeta)
function Limpiar-JuegosRepetidos {
    $porClave = @{}
    foreach ($r in @($script:Datos.Juegos)) {
        $k = Clave-Juego $r
        if ($porClave.ContainsKey($k)) {
            if (($r.Split('\').Count) -gt ($porClave[$k].Split('\').Count)) { $porClave[$k] = $r }
        } else { $porClave[$k] = $r }
    }
    $quedan = @($script:Datos.Juegos | Where-Object { $porClave[(Clave-Juego $_)] -eq $_ -and ([System.IO.Path]::GetFileName($_) -notmatch '(?i)unittest|vconsole|editor|dedicated|server|benchmark') } | Select-Object -Unique)
    if ($quedan.Count -ne @($script:Datos.Juegos).Count) {
        $script:Datos.Juegos.Clear()
        foreach ($r in $quedan) { [void]$script:Datos.Juegos.Add($r) }
        Guardar-Datos
    }
}
function Cargar-Juegos { Limpiar-JuegosRepetidos; $null = Iniciar-Tarea $tJuegos @($script:Datos.Juegos) { Llenar-Juegos } }
function Llenar-Juegos {
    $items = @()
    foreach ($j in @($Sync.Datos)) {
        if (-not $j) { continue }
        $e = 'Optimizado'; $c = $cVerde
        if (-not ($j.Gpu -and $j.Pri)) { $e = 'Sin optimizar'; $c = $cAmarillo }
        if (-not $j.Existe) { $e = 'No se encuentra'; $c = $cRojo }
        $ico = $null; if ($j.Existe) { $ico = Icono-Archivo $j.R }
        $items += , @{ T = ((Nombre-Juego $j.R) + '   ·   ' + [System.IO.Path]::GetDirectoryName($j.R)); E = $e; C = $c; M = $false; D = $j; Ico = $ico }
    }
    Lista-Poner $aJuegos.Lista $items
}
$aJuegos.Actualizar.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = 'Elegí el archivo del juego (termina en .exe)'
    $dlg.Filter = 'Juegos (*.exe)|*.exe'
    $dlg.Multiselect = $true
    if ($dlg.ShowDialog($form) -ne 'OK') { return }
    foreach ($f in $dlg.FileNames) { if (-not ($script:Datos.Juegos -contains $f)) { [void]$script:Datos.Juegos.Add($f) } }
    Guardar-Datos
    $null = Iniciar-Tarea $tJuegoCambiar @{ Rutas = $dlg.FileNames; On = $true } { Cargar-Juegos }
})
$aJuegos.No.Add_Click({
    $sel = Lista-Marcadas $aJuegos.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá los juegos que quieras quitar.'; return }
    $rutas = @($sel | ForEach-Object { $_.R })
    foreach ($r in $rutas) { $script:Datos.Juegos.Remove($r) }
    Guardar-Datos
    $null = Iniciar-Tarea $tJuegoCambiar @{ Rutas = $rutas; On = $false } { Cargar-Juegos }
})

# --- Internet ---
$btnPrueba.Add_Click({
    $lblMbps.Text = '...'; $lblPing.Text = '...'
    $null = Iniciar-Tarea $tPrueba $null {
        $r = $Sync.Datos
        if ($r.Mbps) { $lblMbps.Text = [string]$r.Mbps } else { $lblMbps.Text = '-' }
        if ($r.Ping) {
            $lblPing.Text = [string]$r.Ping
            if ($r.Ping -le 40) { $lblPing.ForeColor = $cVerde } elseif ($r.Ping -le 90) { $lblPing.ForeColor = $cAmarillo } else { $lblPing.ForeColor = $cRojo }
        } else { $lblPing.Text = '-' }
    }
})
function Cargar-Bloqueo { $null = Iniciar-Tarea $tListaBloqueo @{ Listas = $ListasRapidas } { Llenar-Bloqueo } }
$script:WebsBloqueadas = @()
function Llenar-Bloqueo {
    $script:WebsBloqueadas = @(@($Sync.Datos) | Where-Object { $_ })
    if ($Sync.Grandes) { $script:Grandes = $Sync.Grandes }
    $script:TgOn = [bool]$Sync.TgOn
    Leer-CandadosUI
    Filtrar-Webs
}
# Muestra solo las páginas que contienen lo escrito en "Buscar" (sin hacer falta escribir www. ni .com)
$script:VistaWeb = ''
function Filtrar-Webs {
    $mapa = Mapa-Candados
    $q = $txtBuscarWeb.Text.Trim().ToLower() -replace '^(https?://)?(www\.)?', ''
    $items = @()
    if ($script:VistaWeb -eq '') {
        foreach ($d in $script:WebsBloqueadas) {
            if ($q -and ([string]$d).ToLower().IndexOf($q) -lt 0) { continue }
            $items += , (Item-Web $d $mapa)
        }
        $listaWebs.Tag.Vacio = 'No hay páginas bloqueadas.'
        if ($q -and $items.Count -eq 0) { $listaWebs.Tag.Vacio = 'Ninguna página bloqueada contiene "' + $txtBuscarWeb.Text.Trim() + '".' }
    } else {
        # categoría recomendada: las que faltan bloquear vienen marcadas
        $ya = @{}; foreach ($d in $script:WebsBloqueadas) { $ya[[string]$d] = 1 }
        # Primera fila: la lista completa (miles de páginas, en una sola fila)
        if (-not $q -and $UrlListasUI.ContainsKey($script:VistaWeb)) { $items += , (Item-ListaGrande $script:VistaWeb) }
        foreach ($d in $ListasRapidas[$script:VistaWeb]) {
            if ($q -and ([string]$d).ToLower().IndexOf($q) -lt 0) { continue }
            if ($script:VistaWeb -eq 'mensajeria') {
                if ($script:TgOn) {
                    if (@(@($script:CandadosAct) | Where-Object { $_ -and $_.Tg }).Count -gt 0) { $items += , @{ T = $d; E = '🔒 bloqueado'; C = $cAcentoSuave; M = $false; D = $d } }
                    else { $items += , @{ T = $d; E = 'Bloqueado'; C = $cAmarillo; M = $false; D = $d } }
                } else { $items += , @{ T = $d; E = 'Sin bloquear'; C = $cTexto2; M = $true; D = $d } }
            }
            elseif ($ya.ContainsKey($d)) { $items += , (Item-Web $d $mapa) }
            else { $items += , @{ T = $d; E = 'Sin bloquear'; C = $cTexto2; M = $true; D = $d } }
        }
        $listaWebs.Tag.Vacio = 'No hay páginas que coincidan.'
    }
    Lista-Poner $listaWebs $items
    Actualizar-BotonWebs
}
# El botón de abajo dice "Bloquear" o "Desbloquear" según lo que esté marcado
function Actualizar-BotonWebs {
    $t = 'Desbloquear las marcadas'
    if ($script:VistaWeb -eq 'mensajeria') {
        if ($script:TgOn) { $t = 'Desbloquear Telegram' } else { $t = 'Bloquear Telegram por completo' }
    } elseif ($script:VistaWeb -ne '') {
        $ya = @{}; foreach ($d in $script:WebsBloqueadas) { $ya[[string]$d] = 1 }
        $marc = @(Lista-Marcadas $listaWebs)
        $sin = @($marc | Where-Object { -not (Esta-Bloqueada ([string]$_) $ya) })
        if ($marc.Count -eq 0 -or $sin.Count -gt 0) { $t = 'Bloquear las marcadas' }
    }
    if ($btnDesbloquear.Text -ne $t) { $btnDesbloquear.Text = $t; $btnDesbloquear.Invalidate() }
}
function Elegir-VistaWeb([string]$v) {
    $script:VistaWeb = $v
    foreach ($b in $botonesCat) { Estilo-Boton $b ([string]$b.Tag -eq $v) }
    Filtrar-Webs
}
$txtBuscarWeb.Add_TextChanged({ Filtrar-Webs })
Estilo-Boton $botonesCat[0] $true


# Saca las páginas de cualquier texto pegado: links completos, comas, espacios o una por renglón
function Separar-Paginas([string]$texto) {
    $vistas = @{}
    $r = New-Object System.Collections.ArrayList
    $patron = '(?i)(?:https?://)?(?:www\.)?((?:[a-z0-9](?:[a-z0-9\-]*[a-z0-9])?\.)+[a-z]{2,})'
    foreach ($m in [regex]::Matches($texto, $patron)) {
        $d = $m.Groups[1].Value.ToLower().TrimEnd('.')
        if ($d -match '^www\.') { $d = $d.Substring(4) }
        if ($d -match '\.(exe|zip|rar|jpg|jpeg|png|gif|pdf|txt|mp4|mp3|html?|php)$') { continue }
        if (-not $vistas.ContainsKey($d)) { $vistas[$d] = 1; [void]$r.Add($d) }
    }
    return , $r
}
# Junta lo escrito o pegado + las listas marcadas, sin repetir
function Paginas-ABloquear {
    $todas = New-Object System.Collections.ArrayList
    foreach ($d in (Separar-Paginas $txtWeb.Text)) { if (-not $todas.Contains($d)) { [void]$todas.Add($d) } }
    foreach ($k in @($script:CatsMarcadas.Keys)) { foreach ($d in $ListasRapidas[$k]) { if (-not $todas.Contains($d)) { [void]$todas.Add($d) } } }
    return , $todas
}
function Contar-Detectadas {
    $n = (Paginas-ABloquear).Count
    if ($n -eq 0) { $lblDetectadas.Text = $TextoAyudaWeb }
    elseif ($n -eq 1) { $lblDetectadas.Text = 'Se va a bloquear 1 página. Tocá "Bloquear".' }
    else { $lblDetectadas.Text = 'Se van a bloquear ' + $n + ' páginas. Tocá "Bloquear" para bloquearlas todas juntas.' }
}
$txtWeb.Add_TextChanged({ Contar-Detectadas })
$btnBloquear.Add_Click({
    $lista = Paginas-ABloquear
    if ($lista.Count -eq 0) { Mostrar-Aviso 'Escribí o pegá alguna página. Para bloquear una categoría, tocá Redes, Videos, Apuestas o Adultos.'; return }
    $txtWeb.Text = ''
    $script:CatsMarcadas = @{}
    foreach ($bc in $botonesCat) { Estilo-Boton $bc $false }
    Contar-Detectadas
    $null = Iniciar-Tarea $tBloquear @($lista) { [void](Aviso-BloqueoFallo); Cargar-Bloqueo }
})
$btnDesbloquear.Add_Click({
    if ($script:VistaWeb -eq 'mensajeria') {
        # Telegram se bloquea por firewall (app y web), no por el archivo hosts
        $tgOn = $false; try { $tgOn = @(Get-NetFirewallRule -DisplayName 'Optimizador bloqueo: Telegram' -ErrorAction SilentlyContinue).Count -gt 0 } catch {}
        if ($tgOn) {
            if (@(@($script:CandadosAct) | Where-Object { $_ -and $_.Tg }).Count -gt 0) { Mostrar-Aviso ('Telegram tiene candado y no se puede desbloquear sin la contraseña.' + "`n`n" + 'Para sacarlo, tocá "Candados".'); return }
            $null = Iniciar-Tarea $tTelegramOff $null { Cargar-Bloqueo }
        } else {
            $null = Iniciar-Tarea $tTelegramOn $null { Cargar-Bloqueo }
        }
        return
    }
    if ($script:VistaWeb -ne '') {
        # En una categoría: si hay marcadas sin bloquear, se bloquean; si todas las marcadas ya están bloqueadas, se desbloquean
        $ya = @{}; foreach ($d in $script:WebsBloqueadas) { $ya[[string]$d] = 1 }
        $sin = @(@(Lista-Marcadas $listaWebs) | Where-Object { -not (Esta-Bloqueada ([string]$_) $ya) })
        if ($sin.Count -gt 0) {
            $script:ListaOn = $null
            $esp = @($sin | Where-Object { ([string]$_).StartsWith('@lista:') })
            $sel = @($sin | Where-Object { -not ([string]$_).StartsWith('@lista:') })
            if ($esp.Count -gt 0) { $script:ListaOn = ([string]$esp[0]).Substring(7) }
            if ($sel.Count -gt 0) { $null = Iniciar-Tarea $tBloquear @($sel) { [void](Aviso-BloqueoFallo); Seguir-ListaGrande $true } }
            else { Seguir-ListaGrande $true }
            return
        }
    }
    $sel = @(Lista-Marcadas $listaWebs)
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá las páginas que quieras desbloquear.'; return }
    # La fila "Lista completa" se desbloquea aparte
    $script:ListaOff = $null
    $esp = @($sel | Where-Object { ([string]$_).StartsWith('@lista:') })
    if ($esp.Count -gt 0) {
        $catL = ([string]$esp[0]).Substring(7)
        if (Cat-ConCandado $catL) { Mostrar-Aviso ('La lista completa de ' + $NombresCat[$catL] + ' tiene candado (🔒) y no se puede desbloquear.' + "`n`n" + 'Para sacar un candado, tocá "Candados".'); return }
        $script:ListaOff = $catL
        $sel = @($sel | Where-Object { -not ([string]$_).StartsWith('@lista:') })
        if ($sel.Count -eq 0) { Pedir-Clave ('Para desbloquear la lista completa de ' + $NombresCat[$catL] + ' hace falta la contraseña.') { Seguir-ListaGrande $false }; return }
    }
    $mapa = Mapa-Candados
    $trab = @($sel | Where-Object { $mapa.ContainsKey(([string]$_).ToLower()) })
    if ($trab.Count -gt 0) {
        $sel = @($sel | Where-Object { -not $mapa.ContainsKey(([string]$_).ToLower()) })
        if ($sel.Count -eq 0) { Mostrar-Aviso ('Las páginas marcadas tienen candado (🔒) y no se pueden desbloquear así.' + "`n`n" + 'Para sacar un candado, tocá "Candados".'); return }
        $script:SelWebs = $sel
        Mostrar-Confirmacion ([string]$trab.Count + ' de las páginas marcadas tienen candado (🔒) y van a seguir bloqueadas.' + "`n`n" + '¿Desbloquear las otras ' + $sel.Count + '?') 'Sí, desbloquear' {
            Pedir-Clave ('Para desbloquear ' + $script:SelWebs.Count + ' páginas hace falta la contraseña.') { $null = Iniciar-Tarea $tDesbloquear $script:SelWebs { Seguir-ListaGrande $false } }
        }
        return
    }
    $script:SelWebs = $sel
    Pedir-Clave ('Para desbloquear ' + $sel.Count + ' páginas hace falta la contraseña.') { $null = Iniciar-Tarea $tDesbloquear $script:SelWebs { Seguir-ListaGrande $false } }
})
$btnTodasWebs.Add_Click({ Lista-MarcarTodas $listaWebs; Actualizar-BotonWebs })
$listaWebs.Tag.AlCambiar = { param($it) Actualizar-BotonWebs }
$btnRedReset.Add_Click({
    Mostrar-Confirmacion ('¿Reiniciar la red de Windows?' + "`n`n" + 'Arregla la mayoría de los problemas de internet. Después hay que reiniciar la PC, y si usabas un VPN puede que tengas que volver a configurarlo.') 'Sí, reiniciar la red' { $null = Iniciar-Tarea $tRedReset }
})

# --- Concentración ---
$script:ConcActiva = $false
$script:ConcFin = $null
function Llenar-Sitios {
    $marcadas = @{}
    foreach ($it in $listaSitios.Tag.Items) { if ($it.M) { $marcadas[$it.D] = 1 } }
    $items = @()
    foreach ($s in @($script:Datos.Sitios)) { if ($s) { $items += , @{ T = $s; M = ($marcadas.Count -eq 0 -or $marcadas.ContainsKey($s)); D = $s } } }
    Lista-Poner $listaSitios $items
}
$btnAgregarSitio.Add_Click({
    $w = ($txtSitio.Text.Trim().ToLower() -replace '^https?://', '' -replace '/.*$', '' -replace '^www\.', '')
    if ($w -notmatch '^[a-z0-9][a-z0-9\.\-]*\.[a-z]{2,}$') { Mostrar-Aviso 'Escribí una página válida, por ejemplo: twitch.tv'; return }
    if (-not (@($script:Datos.Sitios) -contains $w)) { $script:Datos.Sitios = @($script:Datos.Sitios) + $w; Guardar-Datos }
    $txtSitio.Text = ''
    Llenar-Sitios
})
function Conc-Terminada {
    $script:ConcActiva = $false; $script:ConcFin = $null
    $lblConc.Text = 'Marcá las páginas que te distraen. Se bloquean y se apagan los avisos de Windows. Termina sola a la hora elegida.'
    $lblConc.ForeColor = $cTexto2
}
$btnConcSi.Add_Click({
    if ($script:ConcActiva) { Mostrar-Aviso 'Ya hay una concentración activa. Si querés cambiarla, tocá "Terminar ahora".'; return }
    $sel = Lista-Marcadas $listaSitios
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá al menos una página para bloquear.'; return }
    $script:MinConc = [int]$segDuracion.Valor
    $null = Iniciar-Tarea $tConcentrar @{ Sitios = $sel; Minutos = $script:MinConc; CerrarJuegos = ($segCerrarJ.Valor -eq 'si') } {
        if ($Sync.Conc -and $Sync.Conc.Ok) { $script:ConcActiva = $true; $script:ConcFin = $Sync.Conc.Fin }
    }
})
$btnConcNo.Add_Click({ $null = Iniciar-Tarea $tTerminarConc $null { Conc-Terminada } })
function Actualizar-Conc {
    if (-not $script:ConcActiva) { return }
    if ($script:ConcFin) {
        $resta = ($script:ConcFin - (Get-Date)).TotalSeconds
        if ($resta -le 0) { if (-not $Sync.Ocupado) { $null = Iniciar-Tarea $tTerminarConc $null { Conc-Terminada } }; $script:ConcActiva = $false; return }
        $lblConc.Text = 'Concentración activa  ·  faltan ' + (Formato-Reloj $resta)
    } else { $lblConc.Text = 'Concentración activa (hasta que la termines)' }
    $lblConc.ForeColor = $cVerde
}
function Revisar-ConcGuardada {
    $r = [System.IO.Path]::Combine($CarpetaDatos, 'concentracion.json')
    if (-not (Test-Path -LiteralPath $r)) { return }
    try {
        $j = [System.IO.File]::ReadAllText($r) | ConvertFrom-Json
        $script:ConcActiva = $true
        if ($j.Fin) { $script:ConcFin = [DateTime]::Parse($j.Fin, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind).ToLocalTime() } else { $script:ConcFin = $null }
    } catch {}
}

# --- Pomodoro ---
$script:PomoFase = 'listo'; $script:PomoFin = $null; $script:PomoResto = $null
function Pomo-Reiniciar {
    $script:PomoFase = 'listo'; $script:PomoFin = $null; $script:PomoResto = $null
    $lblPomo.Text = ('{0:00}:00' -f [int]$segPomoT.Valor)
    $lblPomoFase.Text = 'Listo para empezar'
    $btnPomo.Text = 'Empezar'
    Pomo-Hoy
}
function Pomo-Hoy { $n = [int]$script:Datos.Pomodoros[(Hoy)]; $lblPomoHoy.Text = 'Pomodoros completados hoy: ' + $n }
function Pomo-Fase([string]$f) {
    $script:PomoFase = $f
    if ($f -eq 'trabajo') { $min = [int]$segPomoT.Valor; $lblPomoFase.Text = 'Trabajando: concentrate' } else { $min = [int]$segPomoD.Valor; $lblPomoFase.Text = 'Descanso: levantate y estirá' }
    $script:PomoFin = (Get-Date).AddMinutes($min)
    $btnPomo.Text = 'Pausar'
}
$btnPomo.Add_Click({
    if ($script:PomoFase -eq 'listo') { Pomo-Fase 'trabajo'; return }
    if ($script:PomoFin) { $script:PomoResto = ($script:PomoFin - (Get-Date)); $script:PomoFin = $null; $btnPomo.Text = 'Seguir'; return }
    if ($script:PomoResto) { $script:PomoFin = (Get-Date) + $script:PomoResto; $script:PomoResto = $null; $btnPomo.Text = 'Pausar' }
})
$btnPomoReset.Add_Click({ Pomo-Reiniciar })
function Actualizar-Pomo {
    if (-not $script:PomoFin) { return }
    $resta = ($script:PomoFin - (Get-Date)).TotalSeconds
    if ($resta -gt 0) { $lblPomo.Text = Formato-Reloj $resta; return }
    [System.Media.SystemSounds]::Asterisk.Play()
    if ($script:PomoFase -eq 'trabajo') {
        $script:Datos.Pomodoros[(Hoy)] = 1 + [int]$script:Datos.Pomodoros[(Hoy)]; Guardar-Datos; Pomo-Hoy
        Avisar 'Pomodoro terminado' ('Bien hecho. Ahora descansá ' + $segPomoD.Valor + ' minutos.')
        Pomo-Fase 'descanso'
    } else {
        Avisar 'Fin del descanso' 'Volvé a concentrarte.'
        Pomo-Fase 'trabajo'
    }
}

# --- Avisos de Windows ---
$icono = New-Object System.Windows.Forms.NotifyIcon
$icono.Icon = [System.Drawing.SystemIcons]::Information
$icono.Text = 'Optimizador de PC'
$icono.Visible = $true
$icono.Add_BalloonTipClicked({ $form.WindowState = 'Normal'; $form.Activate() })
$icono.Add_DoubleClick({ $form.WindowState = 'Normal'; $form.Activate() })
function Avisar([string]$titulo, [string]$texto) { $icono.ShowBalloonTip(8000, $titulo, $texto, [System.Windows.Forms.ToolTipIcon]::None) }

# --- Pausas ---
$script:ProxPausa = @{}
function Revisar-Pausas {
    if ([Win32Ayuda]::SegundosInactivo() -gt 300) { foreach ($k in $Pausas.Keys) { $script:ProxPausa[$k] = (Get-Date).AddMinutes($Pausas[$k].Min) }; return }
    foreach ($k in $Pausas.Keys) {
        if (-not $script:Datos.Pausas[$k]) { continue }
        if (-not $script:ProxPausa[$k]) { $script:ProxPausa[$k] = (Get-Date).AddMinutes($Pausas[$k].Min); continue }
        if ((Get-Date) -ge $script:ProxPausa[$k]) {
            Avisar $Pausas[$k].T $Pausas[$k].Msj
            $script:ProxPausa[$k] = (Get-Date).AddMinutes($Pausas[$k].Min)
            break
        }
    }
}

# --- Hábitos ---
$script:BorrarHab = $false
function Racha($h) {
    $dias = @{}; foreach ($d in $h.Dias) { $dias[[string]$d] = 1 }
    $n = 0; $f = Get-Date
    if (-not $dias.ContainsKey($f.ToString('yyyy-MM-dd'))) { $f = $f.AddDays(-1) }
    while ($dias.ContainsKey($f.ToString('yyyy-MM-dd'))) { $n++; $f = $f.AddDays(-1) }
    return $n
}
function Llenar-Habitos {
    $items = @()
    foreach ($h in $script:Datos.Habitos) {
        $hecho = (@($h.Dias) -contains (Hoy))
        $r = Racha $h
        if ($script:BorrarHab) { $items += , @{ T = ([string]$h.E + '   ' + $h.N); E = 'Tocá para marcar y borrar'; C = $cRojo; M = $false; D = $h } }
        else {
            $e = 'Racha: ' + $r + ' días'; $c = $cTexto2
            if ($r -ge 3) { $c = $cAmarillo }; if ($r -ge 7) { $c = $cVerde }
            if ($hecho) { $e = 'Hecho hoy  ·  ' + $e }
            $items += , @{ T = ([string]$h.E + '   ' + $h.N); E = $e; C = $c; M = $hecho; D = $h }
        }
    }
    Lista-Poner $listaHab $items
}
$listaHab.Tag.AlCambiar = {
    param($it)
    if ($script:BorrarHab) { return }
    $h = $it.D
    $hoy = Hoy
    if ($it.M) { if (-not ($h.Dias -contains $hoy)) { [void]$h.Dias.Add($hoy) } } else { $h.Dias.Remove($hoy) }
    Guardar-Datos
    Llenar-Habitos
}
$btnAgregarHab.Add_Click({
    $n = $txtHab.Text.Trim()
    if (-not $n) { Mostrar-Aviso 'Escribí el hábito, por ejemplo: "Leer 10 páginas".'; return }
    [void]$script:Datos.Habitos.Add(@{ N = $n; E = $script:EmojiHab; Dias = (New-Object System.Collections.ArrayList); Creado = (Hoy) })
    Guardar-Datos
    $txtHab.Text = ''
    Llenar-Habitos
})
$btnHabEditar.Add_Click({
    if (-not $script:BorrarHab) {
        if ($script:Datos.Habitos.Count -eq 0) { Mostrar-Aviso 'Todavía no hay hábitos.'; return }
        $script:BorrarHab = $true; $btnHabEditar.Text = 'Listo'; $btnHabSemana.Text = 'Borrar los marcados'; Estilo-Boton $btnHabSemana $false $cRojo
    } else {
        $script:BorrarHab = $false; $btnHabEditar.Text = 'Borrar hábitos'; $btnHabSemana.Text = 'Resumen de la semana'; Estilo-Boton $btnHabSemana $false
    }
    Llenar-Habitos
})
$btnHabSemana.Add_Click({
    if ($script:BorrarHab) {
        $sel = Lista-Marcadas $listaHab
        if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá los hábitos que quieras borrar.'; return }
        $script:SelHab = $sel
        Mostrar-Confirmacion ('Se van a borrar ' + $sel.Count + ' hábitos con todo su historial.' + "`n`n" + 'Esto no se puede deshacer.') 'Sí, borrar' {
            foreach ($h in $script:SelHab) { $script:Datos.Habitos.Remove($h) }
            Guardar-Datos; Llenar-Habitos
        }
        return
    }
    $txt = 'Últimos 7 días:' + "`n`n"
    foreach ($h in $script:Datos.Habitos) {
        $n = 0; for ($i = 0; $i -lt 7; $i++) { if (@($h.Dias) -contains (Get-Date).AddDays(-$i).ToString('yyyy-MM-dd')) { $n++ } }
        $txt += [string]$h.N + ':  ' + $n + ' de 7 días' + "`n"
    }
    if ($script:Datos.Habitos.Count -eq 0) { $txt = 'Todavía no hay hábitos.' }
    Mostrar-Aviso $txt
})

# Selector de dibujitos para el hábito (sin escribir: se elige de una grilla)
$Emojis = @('💧', '🏃', '📚', '🧘', '💪', '🥗', '😴', '🦷', '🚭', '🎯', '✍', '🎸', '🧠', '🌞', '🚶', '💊', '🧹', '💻', '🙏', '🌿', '📵', '🛏', '☕', '🎮', '💰', '📝', '🎨', '🍎')
$capaEmoji = New-Object System.Windows.Forms.Panel
$capaEmoji.BackColor = $cLogFondo; $capaEmoji.Visible = $false
$cardEmoji = New-Object System.Windows.Forms.Panel
$cardEmoji.Size = New-Object System.Drawing.Size(420, 330)
$cardEmoji.BackColor = $cPanel
Doble-Buffer $cardEmoji
$cardEmoji.Add_Paint({ param($s, $e) Pintar-Tarjeta $s $e.Graphics })
$capaEmoji.Controls.Add($cardEmoji)
$cardEmoji.Controls.Add((New-Texto 'Elegí un dibujito' 24 18 300 28 $fSub $cTexto))
$i = 0
foreach ($em in $Emojis) {
    $b = New-Boton $em 48 44
    $b.Font = New-Object System.Drawing.Font('Segoe UI Emoji', 15)
    $b.Location = New-Object System.Drawing.Point((24 + ($i % 7) * 54), (58 + [Math]::Floor($i / 7) * 52))
    $b.Tag = $em
    $b.Add_Click({ $script:EmojiHab = $this.Tag; $btnEmoji.Text = $this.Tag; $capaEmoji.Visible = $false })
    $cardEmoji.Controls.Add($b)
    $i++
}
$form.Controls.Add($capaEmoji)
$btnEmoji.Add_Click({
    $capaEmoji.Location = New-Object System.Drawing.Point(0, 0); $capaEmoji.Size = $form.ClientSize
    $cardEmoji.Left = [int](($capaEmoji.Width - $cardEmoji.Width) / 2); $cardEmoji.Top = [int](($capaEmoji.Height - $cardEmoji.Height) / 2)
    $capaEmoji.Visible = $true; $capaEmoji.BringToFront()
})
$form.Add_KeyDown({ param($s, $e) if ($capaEmoji.Visible -and $e.KeyCode -eq 'Escape') { $capaEmoji.Visible = $false } })

# --- Uso de la PC ---
$script:DescProc = @{}
$script:UsoSinGuardar = 0
function Contar-Uso {
    if ([Win32Ayuda]::SegundosInactivo() -gt 120) { return }
    $h = [Win32Ayuda]::GetForegroundWindow()
    if ($h -eq [IntPtr]::Zero) { return }
    $procId = [uint32]0
    [void][Win32Ayuda]::GetWindowThreadProcessId($h, [ref]$procId)
    try { $p = Get-Process -Id $procId -ErrorAction Stop } catch { return }
    $n = $p.ProcessName
    if (-not $script:DescProc.ContainsKey($n)) { $desc = ''; try { $desc = $p.Description } catch {}; if (-not $desc) { $desc = $n }; $script:DescProc[$n] = $desc }
    $nom = $script:DescProc[$n]
    if ($n -eq 'explorer') { $nom = 'Escritorio y carpetas' }
    $hoy = Hoy
    if (-not $script:Datos.Uso.ContainsKey($hoy)) { $script:Datos.Uso[$hoy] = @{} }
    $script:Datos.Uso[$hoy][$nom] = 5 + [int]$script:Datos.Uso[$hoy][$nom]
    $script:UsoSinGuardar++
    if ($script:UsoSinGuardar -ge 12) { $script:UsoSinGuardar = 0; Guardar-Datos }
}
function Llenar-Uso {
    $dias = @()
    switch ($segUso.Valor) { '1' { $dias = @((Get-Date).AddDays(-1).ToString('yyyy-MM-dd')) } '7' { for ($i = 0; $i -lt 7; $i++) { $dias += (Get-Date).AddDays(-$i).ToString('yyyy-MM-dd') } } default { $dias = @((Hoy)) } }
    $suma = @{}; [double]$tot = 0
    foreach ($d in $dias) { if ($script:Datos.Uso.ContainsKey($d)) { foreach ($k in $script:Datos.Uso[$d].Keys) { $suma[$k] = [double]$suma[$k] + [double]$script:Datos.Uso[$d][$k]; $tot += [double]$script:Datos.Uso[$d][$k] } } }
    $items = @()
    foreach ($e in ($suma.GetEnumerator() | Sort-Object Value -Descending)) {
        $pct = 0; if ($tot -gt 0) { $pct = [int](100 * $e.Value / $tot) }
        $items += , @{ T = ($e.Key + '   ·   ' + $pct + '%'); E = (Formato-Duracion $e.Value); C = $cAcentoSuave }
    }
    Lista-Poner $listaUso $items
    $txt = @{ '0' = 'Hoy'; '1' = 'Ayer'; '7' = 'Últimos 7 días' }[[string]$segUso.Valor]
    if ($tot -gt 0) { $lblUsoTotal.Text = $txt + ': ' + (Formato-Duracion $tot) + ' frente a la PC' } else { $lblUsoTotal.Text = $txt + ': sin datos todavía' }
}

# --- Diario ---
$script:DiaVisto = Get-Date
$script:CargandoDia = $false
function Mostrar-Dia {
    $script:CargandoDia = $true
    $k = $script:DiaVisto.ToString('yyyy-MM-dd')
    $cult = [System.Globalization.CultureInfo]::GetCultureInfo('es-AR')
    if ($k -eq (Hoy)) { $lblDia.Text = 'Hoy' } else { $lblDia.Text = $script:DiaVisto.ToString('dddd d \de MMMM', $cult) }
    $e = $script:Datos.Diario[$k]
    if ($e) { $txtDiario.Text = [string]$e.T; Segmentos-Marcar $segAnimo ([string]$e.A) } else { $txtDiario.Text = ''; Segmentos-Marcar $segAnimo $null }
    $btnDiaSig.Visible = ($k -ne (Hoy))
    $script:CargandoDia = $false
}
function Guardar-Dia {
    if ($script:CargandoDia) { return }
    $k = $script:DiaVisto.ToString('yyyy-MM-dd')
    if (-not $txtDiario.Text.Trim() -and -not $segAnimo.Valor) { if ($script:Datos.Diario.ContainsKey($k)) { $script:Datos.Diario.Remove($k) } }
    else { $script:Datos.Diario[$k] = @{ T = $txtDiario.Text; A = [string]$segAnimo.Valor } }
    Guardar-Datos
}
$script:DiarioCambio = $false
$txtDiario.Add_TextChanged({ if (-not $script:CargandoDia) { $script:DiarioCambio = $true } })
$txtDiario.Add_Leave({ if ($script:DiarioCambio) { $script:DiarioCambio = $false; Guardar-Dia } })
$btnDiaAnt.Add_Click({ if ($script:DiarioCambio) { $script:DiarioCambio = $false; Guardar-Dia }; $script:DiaVisto = $script:DiaVisto.AddDays(-1); Mostrar-Dia })
$btnDiaSig.Add_Click({ if ($script:DiarioCambio) { $script:DiarioCambio = $false; Guardar-Dia }; $script:DiaVisto = $script:DiaVisto.AddDays(1); Mostrar-Dia })

# --- Herramientas ---
$btnReparar.Add_Click({
    Mostrar-Confirmacion ('¿Revisar y reparar Windows?' + "`n`n" + 'Tarda entre 10 y 30 minutos. Podés seguir usando la PC mientras tanto, pero no la apagues.') 'Sí, reparar' { $null = Iniciar-Tarea $tReparar }
})
function Cargar-Prog { $null = Iniciar-Tarea $tProgramas $null { Llenar-Prog } }
function Llenar-Prog {
    $items = @(); $pes = 0; $vie = 0
    foreach ($p in @($Sync.Datos)) {
        if (-not $p) { continue }
        $g = ''; $g2 = $null
        if ($p.B -ge 1GB) { $g = 'pesado'; $pes++ }
        if ($p.F -and $p.F -lt (Get-Date).AddYears(-1)) { $g2 = 'viejo'; $vie++ }
        $txt = $p.N; if ($p.Pub) { $txt += '   ·   ' + $p.Pub }
        $e = ''; if ($p.B -gt 0) { $e = Tamano $p.B }
        $items += , @{ T = $txt; E = $e; C = $(if ($p.B -ge 1GB) { $cAmarillo } else { $cTexto2 }); G = $g; G2 = $g2; M = $false; D = $p }
    }
    Lista-Poner $aProg.Lista $items
    Segmentos-Textos $aProg.Filtro @{ '' = ('Todos (' + $items.Count + ')'); 'pesado' = ('Pesados +1 GB (' + $pes + ')'); 'viejo' = ('Instalados hace +1 año (' + $vie + ')') }
}
$aProg.Actualizar.Add_Click({ Cargar-Prog })
$aProg.Si.Add_Click({
    $sel = Lista-Marcadas $aProg.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá los programas que quieras desinstalar.'; return }
    $script:SelProg = $sel
    Mostrar-Confirmacion ('Se van a abrir los desinstaladores de ' + $sel.Count + ' programas, uno por uno.' + "`n`n" + 'Seguí los pasos de cada uno. Si es un juego, se pueden borrar sus partidas guardadas.') 'Empezar' { $null = Iniciar-Tarea $tDesinstalar $script:SelProg { Cargar-Prog } }
})
$aProg.No.Add_Click({ Start-Process 'ms-settings:appsfeatures' })
$aAct.Actualizar.Add_Click({ $null = Iniciar-Tarea $tBuscarAct $null { Llenar-Act } })
function Llenar-Act {
    if ($Sync.Datos -is [hashtable] -and $Sync.Datos.SinWinget) { $aAct.Lista.Tag.Vacio = 'Falta "Instalador de aplicación" de Microsoft. Buscalo gratis en la Microsoft Store y volvé a intentar.'; Lista-Poner $aAct.Lista @(); return }
    $items = @()
    foreach ($a in @($Sync.Datos)) { if ($a) { $items += , @{ T = ($a.N + '   ·   tenés ' + $a.V); E = ('Nueva: ' + $a.D); C = $cVerde; M = $false; D = $a } } }
    if ($items.Count -eq 0) { $aAct.Lista.Tag.Vacio = '¡Todo al día! No hay actualizaciones.' }
    Lista-Poner $aAct.Lista $items
}
$aAct.Si.Add_Click({
    $sel = Lista-Marcadas $aAct.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá los programas que quieras actualizar.'; return }
    $null = Iniciar-Tarea $tActualizar $sel { $null = Iniciar-Tarea $tBuscarAct $null { Llenar-Act } }
})
$aAct.No.Add_Click({
    if ($aAct.Lista.Tag.Items.Count -eq 0) { Mostrar-Aviso 'Primero tocá "Actualizar lista".'; return }
    foreach ($it in $aAct.Lista.Tag.Items) { $it.M = $true }
    $null = Iniciar-Tarea $tActualizar (Lista-Marcadas $aAct.Lista) { $null = Iniciar-Tarea $tBuscarAct $null { Llenar-Act } }
})

# --- Inicio ---
$btnCompleta.Add_Click({ $null = Iniciar-Tarea $tCompleta })
$btnReiniciarPC.Add_Click({
    Mostrar-Confirmacion ('¿Reiniciar la PC ahora?' + "`n`n" + 'Guardá lo que tengas abierto antes. Se reinicia en 10 segundos.') 'Sí, reiniciar' { Start-Process shutdown.exe -ArgumentList '/r /t 10' }
})
$AccionVolver = {
    if ((Hay-Clave) -and ((Es-DnsFamiliar) -or $Sync.EstadoVivo.doh)) { Pedir-Clave 'Volver todo como estaba también quita los bloqueos protegidos. Hace falta la contraseña.' { $null = Iniciar-Tarea $tRestaurarTodo $null { Conc-Terminada } }; return }
    Mostrar-Confirmacion ('¿Volver todo como estaba?' + "`n`n" + 'Se deshacen todos los cambios de "Cambios activos". Las páginas que bloqueaste a mano se quitan desde Internet > Bloquear webs.') 'Sí, volver' { $null = Iniciar-Tarea $tRestaurarTodo $null { Conc-Terminada } }
}
$btnVolver.Add_Click($AccionVolver)
$btnVolver2.Add_Click($AccionVolver)
$btnDeshacer.Add_Click({
    $sel = Lista-Marcadas $listaCambios
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá en la lista lo que quieras deshacer.'; return }
    $script:ClavesDes = @($sel | ForEach-Object { $_.K })
    $hacer = { $null = Iniciar-Tarea $tDeshacer $script:ClavesDes { if ($script:ClavesDes -contains 'conc') { Conc-Terminada } } }
    if ($script:ClavesDes -contains 'bloqueo' -or $script:ClavesDes -contains 'doh' -or ($script:ClavesDes -contains 'dns' -and (Es-DnsFamiliar))) { Pedir-Clave 'Entre lo marcado hay bloqueos protegidos. Hace falta la contraseña.' $hacer } else { & $hacer }
})
$btnActualizar.Add_Click({ Iniciar-Refresco })
$btnCopiar.Add_Click({
    $txt = ($txtLog.Tag.Items | ForEach-Object { $_.T }) -join "`r`n"
    if ($txt) { [System.Windows.Forms.Clipboard]::SetText($txt); $btnCopiar.Text = '¡Copiado!' }
})

# ==========================================================
#   Contraseña para quitar bloqueos
# ==========================================================
function Hash-Clave([string]$sal, [string]$clave) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $b = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($sal + '|' + $clave))
    return [BitConverter]::ToString($b).Replace('-', '')
}
function Hay-Clave { return ($script:Datos.Clave -and $script:Datos.Clave.Hash) }

$capaClave = New-Object System.Windows.Forms.Panel
$capaClave.BackColor = $cLogFondo; $capaClave.Visible = $false
$cardClave = New-Object System.Windows.Forms.Panel
$cardClave.Size = New-Object System.Drawing.Size(460, 330)
$cardClave.BackColor = $cPanel
Doble-Buffer $cardClave
$cardClave.Add_Paint({ param($s, $e) Pintar-Tarjeta $s $e.Graphics })
$capaClave.Controls.Add($cardClave)
$lblClaveTit = New-Texto '' 28 22 404 28 $fSub $cTexto
$cardClave.Controls.Add($lblClaveTit)
$lblClaveTxt = New-Texto '' 28 54 404 44 $fDesc $cTexto2
$cardClave.Controls.Add($lblClaveTxt)
$lblClave1 = New-Texto 'Contraseña' 28 104 404 20 $fNegrita $cTexto
$cardClave.Controls.Add($lblClave1)
$txtClave1 = New-Object System.Windows.Forms.TextBox
$txtClave1.UseSystemPasswordChar = $true
$txtClave1.BackColor = $cPanel2; $txtClave1.ForeColor = $cTexto; $txtClave1.BorderStyle = 'FixedSingle'
$txtClave1.Font = New-Object System.Drawing.Font('Segoe UI', 12)
$txtClave1.Location = New-Object System.Drawing.Point(28, 126); $txtClave1.Width = 404
$cardClave.Controls.Add($txtClave1)
$lblClave2 = New-Texto 'Repetila' 28 164 404 20 $fNegrita $cTexto
$cardClave.Controls.Add($lblClave2)
$txtClave2 = New-Object System.Windows.Forms.TextBox
$txtClave2.UseSystemPasswordChar = $true
$txtClave2.BackColor = $cPanel2; $txtClave2.ForeColor = $cTexto; $txtClave2.BorderStyle = 'FixedSingle'
$txtClave2.Font = New-Object System.Drawing.Font('Segoe UI', 12)
$txtClave2.Location = New-Object System.Drawing.Point(28, 186); $txtClave2.Width = 404
$cardClave.Controls.Add($txtClave2)
$lblClaveErr = New-Texto '' 28 222 404 22 $fNegrita $cRojo
$cardClave.Controls.Add($lblClaveErr)
$btnClaveNo = New-Boton 'Cancelar' 196 44
$btnClaveNo.Location = New-Object System.Drawing.Point(28, 256)
$cardClave.Controls.Add($btnClaveNo)
$btnClaveSi = New-Boton 'Aceptar' 196 44 $true
$btnClaveSi.Location = New-Object System.Drawing.Point(236, 256)
$cardClave.Controls.Add($btnClaveSi)
$btnClaveQuitar = New-Boton 'Quitar la contraseña' 404 34
$btnClaveQuitar.Location = New-Object System.Drawing.Point(28, 306)
$cardClave.Controls.Add($btnClaveQuitar)
$form.Controls.Add($capaClave)
$script:ModoClave = ''
$script:AlAcertar = $null

function Mostrar-CapaClave([string]$modo) {
    $script:ModoClave = $modo
    $txtClave1.Text = ''; $txtClave2.Text = ''; $lblClaveErr.Text = ''
    $doble = ($modo -eq 'crear')
    $lblClave2.Visible = $doble; $txtClave2.Visible = $doble
    $btnClaveQuitar.Visible = ($modo -eq 'crear' -and (Hay-Clave))
    if ($doble) { $lblClaveErr.Top = 222; $btnClaveNo.Top = 256; $btnClaveSi.Top = 256 } else { $lblClaveErr.Top = 162; $btnClaveNo.Top = 196; $btnClaveSi.Top = 196 }
    $cardClave.Height = $btnClaveSi.Bottom + 26
    if ($btnClaveQuitar.Visible) { $btnClaveQuitar.Top = $btnClaveSi.Bottom + 10; $cardClave.Height = $btnClaveQuitar.Bottom + 22 }
    $capaClave.Location = New-Object System.Drawing.Point(0, 0); $capaClave.Size = $form.ClientSize
    $cardClave.Left = [int](($capaClave.Width - $cardClave.Width) / 2); $cardClave.Top = [int](($capaClave.Height - $cardClave.Height) / 2)
    $capaClave.Visible = $true; $capaClave.BringToFront()
    [void]$txtClave1.Focus()
}
# Pide la contraseña antes de hacer algo protegido (si no hay contraseña, lo hace directo)
function Pedir-Clave([string]$motivo, [scriptblock]$alAcertar) {
    if (-not (Hay-Clave)) { & $alAcertar; return }
    $script:AlAcertar = $alAcertar
    $lblClaveTit.Text = 'Escribí la contraseña'
    $lblClaveTxt.Text = $motivo
    Mostrar-CapaClave 'pedir'
}
function Crear-Clave {
    $lblClaveTit.Text = 'Elegí una contraseña'
    $lblClaveTxt.Text = 'Se va a pedir cada vez que quieras desbloquear una página. Si la olvidás, no se puede recuperar desde el programa.'
    Mostrar-CapaClave 'crear'
}
$btnClaveNo.Add_Click({ $capaClave.Visible = $false; $script:AlAcertar = $null })
$btnClaveSi.Add_Click({
    if ($script:ModoClave -eq 'pedir') {
        $c = $script:Datos.Clave
        if ((Hash-Clave $c.Sal $txtClave1.Text) -eq $c.Hash) {
            $capaClave.Visible = $false
            $acc = $script:AlAcertar; $script:AlAcertar = $null
            if ($acc) { & $acc }
        } else { $lblClaveErr.Text = 'Contraseña incorrecta.'; $txtClave1.Text = ''; [void]$txtClave1.Focus() }
    } else {
        if ($txtClave1.Text.Length -lt 4) { $lblClaveErr.Text = 'Tiene que tener al menos 4 caracteres.'; return }
        if ($txtClave1.Text -ne $txtClave2.Text) { $lblClaveErr.Text = 'Las dos no son iguales.'; return }
        $sal = [guid]::NewGuid().ToString('N')
        $script:Datos.Clave = @{ Sal = $sal; Hash = (Hash-Clave $sal $txtClave1.Text) }
        Guardar-Datos
        $capaClave.Visible = $false
        Mostrar-EstadoClave
        # Que los navegadores no puedan saltearse el bloqueo
        $null = Iniciar-Tarea $tToggle @{ K = 'doh'; On = $true }
    }
})
$btnClaveQuitar.Add_Click({
    $script:Datos.Clave = $null
    Guardar-Datos
    $capaClave.Visible = $false
    Mostrar-EstadoClave
    $null = Iniciar-Tarea $tToggle @{ K = 'doh'; On = $false }
})
foreach ($t in @($txtClave1, $txtClave2)) { $t.Add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Enter') { $e.SuppressKeyPress = $true; $btnClaveSi.Focus(); [void]$btnClaveSi.GetType().GetMethod('OnClick', [System.Reflection.BindingFlags]'NonPublic,Instance').Invoke($btnClaveSi, @([EventArgs]::Empty)) } }) }
$form.Add_KeyDown({ param($s, $e) if ($capaClave.Visible -and $e.KeyCode -eq 'Escape') { $capaClave.Visible = $false } })
function Mostrar-EstadoClave {
    if (Hay-Clave) { $lblClave.Text = 'Protegido con contraseña'; $btnClave.Text = 'Contraseña: puesta ✓' }
    else { $lblClave.Text = 'Sin contraseña'; $btnClave.Text = 'Poner contraseña' }
    $btnClave.Invalidate()
}
$btnClave.Add_Click({
    if (Hay-Clave) { Pedir-Clave 'Para cambiar o quitar la contraseña, primero escribí la actual.' { Crear-Clave } } else { Crear-Clave }
})
function Es-DnsFamiliar { return ([string]$Sync.EstadoVivo.DNS -like '208.67.222.123*') }

# ==========================================================
#   Opciones nuevas
# ==========================================================
# --- Liberar memoria ---
$aProc.No.Add_Click({ $null = Iniciar-Tarea $tLiberarMemoria $null { Cargar-Proc } })

# --- Servicios ---
function Cargar-Serv { $null = Iniciar-Tarea $tServicios $null { Llenar-Serv } }
function Llenar-Serv {
    $items = @(); $ap = 0
    foreach ($s in @($Sync.Datos)) {
        if (-not $s) { continue }
        $txt = $s.T + '   ·   ' + $s.D
        if ($s.Ojo) { $txt += '   ·   OJO: ' + $s.Ojo }
        if ($s.Apagado) { $e = 'Apagado'; $c = $cVerde; $g = 'off'; $ap++ } else { $e = 'Encendido'; $c = $cTexto2; $g = 'on' }
        $items += , @{ T = $txt; E = $e; C = $c; G = $g; M = $false; D = $s }
    }
    Lista-Poner $aServ.Lista $items
    Segmentos-Textos $aServ.Filtro @{ '' = ('Todos (' + $items.Count + ')'); 'on' = ('Encendidos (' + ($items.Count - $ap) + ')'); 'off' = ('Apagados (' + $ap + ')') }
}
$aServ.Actualizar.Add_Click({ Cargar-Serv })
$aServ.Si.Add_Click({
    $sel = Lista-Marcadas $aServ.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá los servicios que quieras apagar.'; return }
    $script:SelServ = $sel
    $ojos = @($sel | Where-Object { $_.Ojo } | ForEach-Object { '- ' + $_.T + ': ' + $_.Ojo })
    $txt = 'Se van a apagar ' + $sel.Count + ' servicios. Se pueden volver a encender cuando quieras.'
    if ($ojos.Count -gt 0) { $txt += "`n`nAtención:`n" + ($ojos -join "`n") }
    Mostrar-Confirmacion $txt 'Sí, apagar' { $null = Iniciar-Tarea $tServiciosCambiar @{ Items = $script:SelServ; On = $false } { Cargar-Serv } }
})
$aServ.No.Add_Click({
    $sel = Lista-Marcadas $aServ.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá los servicios que quieras volver a encender.'; return }
    $null = Iniciar-Tarea $tServiciosCambiar @{ Items = $sel; On = $true } { Cargar-Serv }
})

# --- Prueba de rendimiento ---
function Llenar-Pruebas {
    $items = @()
    for ($i = $script:Datos.Pruebas.Count - 1; $i -ge 0; $i--) {
        $p = $script:Datos.Pruebas[$i]
        $f = ''; try { $f = ([DateTime]::Parse([string]$p.Fecha, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::RoundtripKind)).ToLocalTime().ToString('dd/MM/yyyy HH:mm') } catch {}
        $c = $cRojo; if ([int]$p.Total -ge 50) { $c = $cAmarillo }; if ([int]$p.Total -ge 75) { $c = $cVerde }
        $items += , @{ T = ($f + '   ·   procesador ' + $p.Cpu + ', disco ' + $p.Disco + ', memoria ' + $p.Mem); E = ([string]$p.Total + ' puntos'); C = $c }
    }
    Lista-Poner $listaPruebas $items
}
$btnPruebaPC.Add_Click({
    $lblPuntaje.Text = '...'
    $null = Iniciar-Tarea $tPruebaPC $null {
        $r = $Sync.Datos
        if ($r -and $r.Prueba) {
            $lblPuntaje.Text = [string]$r.Total
            $lblPunDet.Text = "Procesador: " + $r.Cpu + " puntos`nDisco: " + $r.Disco + " puntos`nMemoria libre: " + $r.Mem + " puntos"
            [void]$script:Datos.Pruebas.Add(@{ Fecha = (Get-Date).ToString('o'); Total = $r.Total; Cpu = $r.Cpu; Disco = $r.Disco; Mem = $r.Mem })
            Guardar-Datos; Llenar-Pruebas
        }
    }
})

# --- Duplicados ---
function Cargar-Dup { $null = Iniciar-Tarea $tDuplicados $null { Llenar-Dup } }
function Llenar-Dup {
    $items = @(); $cop = 0
    foreach ($a in @($Sync.Datos)) {
        if (-not $a) { continue }
        $txt = [System.IO.Path]::GetFileName($a.R) + '   ·   ' + [System.IO.Path]::GetFileName([System.IO.Path]::GetDirectoryName($a.R)) + '   ·   grupo ' + $a.Gr
        if ($a.Orig) { $items += , @{ T = $txt; E = ('Original · ' + (Tamano $a.B)); C = $cVerde; G = 'orig'; M = $false; D = $a } }
        else { $items += , @{ T = $txt; E = ('Copia · ' + (Tamano $a.B)); C = $cAmarillo; G = 'copia'; M = $true; D = $a }; $cop++ }
    }
    $aDup.Lista.Tag.Vacio = 'No hay archivos repetidos. ¡Bien!'
    Lista-Poner $aDup.Lista $items
    Segmentos-Textos $aDup.Filtro @{ '' = ('Todos (' + $items.Count + ')'); 'copia' = ('Solo copias (' + $cop + ')') }
}
$aDup.Actualizar.Add_Click({ Cargar-Dup })
$aDup.Si.Add_Click({
    $sel = Lista-Marcadas $aDup.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá los archivos que quieras mandar a la papelera.'; return }
    $script:SelDup = $sel
    [double]$t = 0; foreach ($x in $sel) { $t += $x.B }
    Mostrar-Confirmacion ('Se van a mandar ' + $sel.Count + ' archivos (' + (Tamano $t) + ') a la papelera.' + "`n`n" + 'Si te arrepentís, los recuperás desde la papelera.') 'Sí, a la papelera' { $null = Iniciar-Tarea $tPapeleraArchivos $script:SelDup { Cargar-Dup } }
})
$aDup.No.Add_Click({
    $sel = Lista-Marcadas $aDup.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá un archivo para ver dónde está.'; return }
    Start-Process explorer.exe -ArgumentList ('/select,"' + $sel[0].R + '"')
})

# --- Qué ocupa el disco ---
$script:RutaOcupa = 'C:\'
function Medir-Ruta([string]$r) {
    $script:RutaOcupa = $r
    $lblRuta.Text = $r
    $null = Iniciar-Tarea $tQueOcupa $r { Llenar-Ocupa }
}
function Llenar-Ocupa {
    $d = $Sync.Datos
    if (-not $d) { return }
    [double]$tot = 0; foreach ($x in $d.Lista) { $tot += $x.B }
    $items = @()
    foreach ($x in $d.Lista) {
        $pct = 0; if ($tot -gt 0) { $pct = [Math]::Round(100 * $x.B / $tot) }
        $nom = $x.N; if ($x.Dir) { $nom = '[carpeta]  ' + $nom }
        $c = $cTexto2; if ($pct -ge 20) { $c = $cAmarillo }; if ($pct -ge 40) { $c = $cRojo }
        $items += , @{ T = ($nom + '   ·   ' + $pct + '%'); E = (Tamano $x.B); C = $c; D = $x }
    }
    Lista-Poner $listaOcupa $items
}
$btnMedir.Add_Click({ Medir-Ruta $script:RutaOcupa })
$btnSubir.Add_Click({
    $p = [System.IO.Path]::GetDirectoryName($script:RutaOcupa.TrimEnd('\'))
    if ($p) { if ($p.Length -eq 2) { $p += '\' }; Medir-Ruta $p }
})
$listaOcupa.Tag.AlTocar = { param($it) if ($it.D.Dir) { Medir-Ruta $it.D.R } else { Start-Process explorer.exe -ArgumentList ('/select,"' + $it.D.R + '"') } }

# --- Restos de programas ---
function Cargar-Restos { $null = Iniciar-Tarea $tRestos $null { Llenar-Restos } }
function Llenar-Restos {
    $items = @()
    foreach ($a in @($Sync.Datos)) { if ($a) { $items += , @{ T = ($a.N + '   ·   ' + [System.IO.Path]::GetDirectoryName($a.R) + '   ·   sin uso desde ' + $a.F.ToString('MM/yyyy')); E = (Tamano $a.B); C = $cAmarillo; M = $false; D = $a } } }
    $aRestos.Lista.Tag.Vacio = 'No se encontraron restos de programas. ¡Bien!'
    Lista-Poner $aRestos.Lista $items
}
$aRestos.Actualizar.Add_Click({ Cargar-Restos })
$aRestos.Si.Add_Click({
    $sel = Lista-Marcadas $aRestos.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá las carpetas que quieras mandar a la papelera.'; return }
    $script:SelRestos = $sel
    Mostrar-Confirmacion ('Se van a mandar ' + $sel.Count + ' carpetas a la papelera.' + "`n`n" + 'Revisá que no sean de un juego o programa que todavía usás. Si algo deja de andar, recuperalas desde la papelera.') 'Sí, a la papelera' { $null = Iniciar-Tarea $tPapeleraCarpetas $script:SelRestos { Cargar-Restos } }
})
$aRestos.No.Add_Click({
    $sel = Lista-Marcadas $aRestos.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá una carpeta para abrirla.'; return }
    Start-Process explorer.exe -ArgumentList ('"' + $sel[0].R + '"')
})

# --- Drivers de video ---
$btnDrivers.Add_Click({
    $null = Iniciar-Tarea $tDriversGPU $null {
        $l = @($Sync.Datos.Links)
        if ($l.Count -gt 0) {
            $script:LinksGPU = $l
            Mostrar-Confirmacion ('¿Abrir la página oficial para bajar los drivers más nuevos?' + "`n`n" + 'Ahí elegís tu modelo (o se detecta solo) y los instalás como cualquier programa.') 'Abrir la página' { foreach ($x in $script:LinksGPU) { Start-Process $x } }
        }
    }
})

# --- Mi red ---
$btnMiRed.Add_Click({
    $null = Iniciar-Tarea $tMiRed $null {
        $items = @()
        foreach ($a in @($Sync.Datos)) {
            if (-not $a) { continue }
            $tit = ''
            if ($a.Nom) { $tit = $a.Nom } elseif ($a.Marca) { $tit = $a.Marca } elseif ($a.Priv) { $tit = 'Celular o tablet' } else { $tit = 'Aparato' }
            $sub = $a.Ip
            if ($a.Marca -and $a.Marca -ne $tit) { $sub += '   ·   ' + $a.Marca }
            if ($a.Priv) { $sub += '   ·   celular/tablet' }
            if ($a.Mac) { $sub += '   ·   ' + $a.Mac }
            $c = $cTexto2; if ($a.Tipo -eq 'Esta PC') { $c = $cVerde } elseif ($a.Tipo -eq 'Router') { $c = $cAcentoSuave }
            $items += , @{ T = $tit; S = $sub; E = $a.Tipo; C = $c; D = $a }
        }
        Lista-Poner $listaRed $items
    }
})

# --- Mis juegos (buscar solos) ---
$aJuegos.Si.Add_Click({
    $null = Iniciar-Tarea $tDetectarJuegos $null {
        $nuevos = @()
        $claves = @{}; foreach ($r in @($script:Datos.Juegos)) { $claves[(Clave-Juego $r)] = 1 }
        foreach ($f in @($Sync.Datos)) { if ($f -and -not $claves.ContainsKey((Clave-Juego $f))) { [void]$script:Datos.Juegos.Add($f); $claves[(Clave-Juego $f)] = 1; $nuevos += $f } }
        Guardar-Datos
        if ($nuevos.Count -gt 0) { $null = Iniciar-Tarea $tJuegoCambiar @{ Rutas = $nuevos; On = $true } { Cargar-Juegos } }
        else { Cargar-Juegos }
    }
})

# --- Seguridad ---
$btnRevisar.Add_Click({
    $null = Iniciar-Tarea $tSeguridad $null {
        $items = @()
        foreach ($x in @($Sync.Datos)) {
            if (-not $x) { continue }
            if ($x.Ok -eq $true) { $e = 'Bien'; $c = $cVerde } elseif ($x.Ok -eq $false) { $e = 'Revisar'; $c = $cRojo } else { $e = 'Sin datos'; $c = $cTexto2 }
            $items += , @{ T = ($x.T + '   ·   ' + $x.Det); E = $e; C = $c }
        }
        Lista-Poner $listaSeg $items
    }
})
$btnAnalizar.Add_Click({ $null = Iniciar-Tarea $tAnalizar })
$btnAbrirSeg.Add_Click({ Start-Process 'windowsdefender:' })
$btnAbrirWU.Add_Click({ Start-Process 'ms-settings:windowsupdate' })

# --- Apps de Windows ---
function Cargar-AppsWin { $null = Iniciar-Tarea $tAppsWin $null { Llenar-AppsWin } }
function Llenar-AppsWin {
    $items = @()
    foreach ($a in @($Sync.Datos)) {
        if (-not $a) { continue }
        $txt = $a.N; if ($a.Ojo) { $txt += '   ·   OJO: ' + $a.Ojo }
        $items += , @{ T = $txt; E = 'Instalada'; C = $cTexto2; M = $false; D = $a }
    }
    $aAppsWin.Lista.Tag.Vacio = 'No quedan apps para quitar. ¡Windows está limpio!'
    Lista-Poner $aAppsWin.Lista $items
}
$aAppsWin.Actualizar.Add_Click({ Cargar-AppsWin })
$aAppsWin.Si.Add_Click({
    $sel = Lista-Marcadas $aAppsWin.Lista
    if ($sel.Count -eq 0) { Mostrar-Aviso 'Marcá las apps que quieras quitar.'; return }
    $script:SelAW = $sel
    Mostrar-Confirmacion ('Se van a quitar ' + $sel.Count + ' apps de Windows.' + "`n`n" + 'Si alguna te hace falta después, la volvés a instalar gratis desde la Microsoft Store.') 'Sí, quitar' { $null = Iniciar-Tarea $tAppsWinQuitar $script:SelAW { Cargar-AppsWin } }
})
$aAppsWin.No.Add_Click({ Start-Process 'ms-windows-store:' })

# Frenar lo que se está haciendo
$btnCancelar.Add_Click({
    if (-not $script:Tarea) { return }
    Mostrar-Confirmacion ('¿Frenar lo que se está haciendo?' + "`n`n" + 'Lo que ya se hizo queda hecho. Si era una medición o una búsqueda, no pasa nada.') 'Sí, frenar' {
        if ($script:Tarea) {
            $script:AlTerminar = $null
            try { $null = $script:Tarea.PS.BeginStop($null, $null) } catch {}
            $Sync.Paso = 'Cancelado'
            Log 'Cancelado.'
        }
    }
})

# ==========================================================
#   Relojes: pantalla en vivo, estado y cosas que pasan solas
# ==========================================================
$reloj = New-Object System.Windows.Forms.Timer
$reloj.Interval = 150
$reloj.Add_Tick({
    $l = $null
    $hubo = $false
    while ($Sync.Cola.TryDequeue([ref]$l)) { Lista-Log $txtLog $l; $hubo = $true }
    if ($hubo) { Lista-AlFinal $txtLog; $btnCopiar.Text = 'Copiar' }
    if ($Sync.Ocupado) { $relleno.BackColor = $cAcento }
    if ($btnCancelar.Visible -ne [bool]$Sync.Ocupado) { $btnCancelar.Visible = [bool]$Sync.Ocupado }
    Dibujar-Progreso
    # El brillo de las tarjetas solo se revisa si el mouse se movió (antes se recorrían todas cada 150 ms)
    if ($form.ContainsFocus) {
        $pm = [System.Windows.Forms.Control]::MousePosition
        if ($pm -ne $script:UltimoMouse) { $script:UltimoMouse = $pm; Revisar-HoverTarjetas }
    }
    Actualizar-Conc
    Actualizar-Pomo
    if ($script:Tarea -and $script:Tarea.H.IsCompleted) {
        try { $null = $script:Tarea.PS.EndInvoke($script:Tarea.H) } catch { if ($Sync.Paso -ne 'Cancelado') { Log-Pantalla ('Error: ' + $_.Exception.Message) } }
        foreach ($er in $script:Tarea.PS.Streams.Error) { Log-Pantalla ('Error: ' + $er.ToString()) }
        $script:Tarea.PS.Dispose(); $script:Tarea.RS.Close(); $script:Tarea = $null
        $Sync.Ocupado = $false
        $lblTrabajo.Text = ''
        Ajustar-Derecha   # terminó la tarea: ocultar el panel de la derecha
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
        $script:Refresco.PS.Dispose(); $script:Refresco.RS.Close(); $script:Refresco = $null
        if ($script:RefrescoViejo) { $script:RefrescoViejo = $false; Iniciar-Refresco } else { Llenar-Estado }
    }
})

$relojLento = New-Object System.Windows.Forms.Timer
$relojLento.Interval = 5000
$relojLento.Add_Tick({
    Contar-Uso
    Revisar-Pausas
    # Revisar la PC solo mientras usás el programa: si estás jugando con él atrás, no gasta nada
    if ($form.Visible -and $form.WindowState -ne 'Minimized' -and $form.ContainsFocus) { Iniciar-Refresco }
    if ($script:SeccionActual -eq 'Bienestar' -and $pestDes.Actual -eq 'Uso de la PC') { Llenar-Uso }
})

$form.Add_FormClosing({
    param($s, $ev)
    if ($Sync.Ocupado) {
        $ev.Cancel = $true
        Mostrar-Aviso 'Todavía se está trabajando. Esperá a que termine para cerrar.'
        return
    }
    if ($script:DiarioCambio) { Guardar-Dia }
    Guardar-Datos
})

$form.Add_Resize({ Ajustar-Tamanos })
# Al volver al programa, los datos se ponen al día enseguida
$form.Add_Activated({ if ($reloj.Enabled) { Iniciar-Refresco } })

$form.Add_Shown({
    Cargar-Datos
    if ($script:Datos.Tema -and $script:Datos.Tema -ne 'Azul') { Aplicar-Tema $script:Datos.Tema }
    Poner-Menu 'menu'
    if (-not ($script:Datos.Pruebas -is [System.Collections.ArrayList])) { $script:Datos.Pruebas = New-Object System.Collections.ArrayList }
    Mostrar-EstadoClave
    $lblConexion.Text = '●  Abierto como administrador'
    $lblConexion.ForeColor = $cVerde
    Mostrar-Seccion 'Inicio'
    Menu-Scroll 0
    Ajustar-Tamanos
    Pomo-Reiniciar
    Revisar-ConcGuardada
    $reloj.Start()
    $relojLento.Start()
    Iniciar-Refresco
    Log 'Hola! Elegí qué hacer en el menú de arriba a la izquierda.'
})

$DescBotones = [ordered]@{
    'OPTIMIZAR TODO' = 'Aplica de una vez todos los ajustes seguros. Después podés deshacer cada uno en "Cambios activos".'
    'Volver todo como estaba' = 'Deshace todos los cambios del programa y deja Windows como estaba antes.'
    'Deshacer las marcadas' = 'Vuelve atrás solo los cambios que marcaste en la lista.'
    'Medir el rendimiento de la PC' = 'Hace una prueba corta del procesador, la memoria y el disco, y te da un puntaje de 0 a 100.'
    'Activar modo gaming' = 'Prende de una: máximo rendimiento, modo juego, sin grabación de fondo y sin avisos de Windows.'
    'Desactivar modo gaming' = 'Apaga todo lo que prendió el modo gaming y deja la PC como antes.'
    'Probar mi conexión' = 'Mide la velocidad de bajada, de subida y el ping de tu internet.'
    'Actualizar lista' = 'Vuelve a revisar y muestra la lista al día.'
    'Marcar todas' = 'Marca todos los elementos de la lista de una vez.'
    'Copiar' = 'Copia lo que pasó en el registro, por si lo querés mandar o guardar.'
    '🔒 Candados' = 'Trabá una categoría o las páginas que marques por días o con su propia contraseña. Ni borrándolas a mano se desbloquean.'
    'Cerrar marcados' = 'Cierra los programas que marcaste para liberar memoria.'
    'Liberar memoria (sin cerrar nada)' = 'Le pide a cada programa que suelte la memoria que no está usando, sin cerrarlo.'
    'Sacar del arranque' = 'Los programas marcados dejan de abrirse solos al prender la PC.'
    'Volver a activar' = 'Los programas marcados vuelven a abrirse solos al prender la PC.'
    'Apagar marcados' = 'Apaga los servicios marcados para que no trabajen por atrás.'
    'Volver a encender marcados' = 'Vuelve a encender los servicios marcados, como estaban.'
    'Limpiar lo marcado' = 'Borra los restos marcados. No toca tus archivos.'
    'Analizar de nuevo' = 'Vuelve a calcular cuánto espacio se puede liberar.'
    'Mandar a la papelera' = 'Manda lo marcado a la papelera. Si te arrepentís, lo recuperás de ahí.'
    'Abrir la carpeta del marcado' = 'Abre la carpeta donde está lo que marcaste, para revisarlo.'
    'Medir' = 'Calcula qué carpetas ocupan más lugar en el disco.'
    'Subir' = 'Vuelve a la carpeta anterior.'
    'Buscar mis juegos' = 'Encuentra los juegos de Steam, Epic y Riot y los pone a andar con la mejor placa de video.'
    'Quitar los marcados' = 'Saca los juegos marcados de la lista y les quita la prioridad.'
    'Desinstalar marcados' = 'Desinstala los programas marcados.'
    'Abrir "Aplicaciones" de Windows' = 'Abre la pantalla de Windows para ver y desinstalar programas.'
    'Actualizar marcados' = 'Actualiza los programas marcados a su última versión.'
    'Marcar todos y actualizar' = 'Actualiza todos los programas que tengan versión nueva.'
    'Quitar las marcadas' = 'Desinstala las apps de Windows marcadas.'
    'Abrir la Microsoft Store' = 'Abre la tienda de Windows.'
    'Bloquear' = 'Bloquea las páginas escritas arriba en toda la PC, aunque el programa esté cerrado.'
    'Desbloquear las marcadas' = 'Vuelve a permitir las páginas marcadas (pide la contraseña si pusiste una).'
    'Poner contraseña' = 'Pide una contraseña cada vez que quieras sacar un bloqueo.'
    'Contraseña: puesta ✓' = 'Hay contraseña: hace falta para desbloquear páginas. Tocalo para cambiarla o quitarla.'
    'Quitar la contraseña' = 'Deja de pedir contraseña para sacar bloqueos.'
    'Empezar concentración' = 'Bloquea por un rato las páginas que te distraen.'
    'Terminar ahora' = 'Termina la concentración antes de tiempo.'
    'Agregar hábito' = 'Suma un hábito nuevo para marcar cada día.'
    'Borrar hábitos' = 'Borra los hábitos marcados.'
    'Resumen de la semana' = 'Muestra cómo te fue con tus hábitos y tu tiempo en la semana.'
    'Analizar con el antivirus' = 'Hace un análisis rápido con el antivirus de Windows.'
    'Abrir Seguridad de Windows' = 'Abre el panel de seguridad de Windows.'
    'Buscar actualizaciones de Windows' = 'Revisa si Windows tiene actualizaciones pendientes.'
    'Buscar aparatos conectados' = 'Muestra los aparatos conectados a tu red de internet.'
    'Revisar ahora' = 'Vuelve a revisar el estado ahora mismo.'
    'Reiniciar la PC' = 'Reinicia la PC para que se apliquen los cambios que lo necesitan.'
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
#   Candados: trabar páginas por días o con su propia contraseña
# ==========================================================
$NombresCat = @{ redes = 'Redes'; videos = 'Videos'; apuestas = 'Apuestas'; adultos = 'Adultos'; mensajeria = 'Mensajería' }
$ArchCandadosUI = [System.IO.Path]::Combine($env:ProgramData, 'OptimizadorPC\guardian\candados.json')
$script:CandadosAct = @()
function Fecha-Candado($c) {
    if (-not $c.Hasta) { return $null }
    try { return [DateTime]::Parse([string]$c.Hasta, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) } catch { return $null }
}
$script:CandT = $null; $script:CandRaw = @(); $script:MapaCand = $null
function Leer-CandadosUI {
    # Solo se vuelve a leer si el archivo cambió (puede tener miles de páginas)
    $t = $null; if (Test-Path -LiteralPath $ArchCandadosUI) { $t = (Get-Item -LiteralPath $ArchCandadosUI).LastWriteTimeUtc }
    if ($t -ne $script:CandT) {
        $r = @()
        if ($t) { try { $j = [System.IO.File]::ReadAllText($ArchCandadosUI) | ConvertFrom-Json; $r = @($j | Where-Object { $_ -and $_.Id }) } catch {} }
        $script:CandRaw = $r; $script:CandT = $t
    }
    $ahora = [DateTime]::Now
    $act = @($script:CandRaw | Where-Object { $v = Fecha-Candado $_; ($v -and $v -gt $ahora) -or $_.Hash })
    if ($act.Count -ne @($script:CandadosAct).Count -or $null -eq $script:MapaCand -or $t -ne $script:MapaT) { $script:MapaCand = $null; $script:MapaT = $t }
    $script:CandadosAct = $act
}
function Cat-ConCandado([string]$cat) {
    foreach ($c in @($script:CandadosAct)) { if ([string]$c.Categoria -eq $cat -or ([string]$c.Nombre).ToLower() -eq $cat) { return $true } }
    return $false
}
$UrlListasUI = @{ adultos = 76800; apuestas = 6700 }
$script:Grandes = @{}
function Esta-Bloqueada([string]$d, $ya) {
    if ($d.StartsWith('@lista:')) { $g = $script:Grandes[$d.Substring(7)]; return [bool]($g -and $g.On) }
    return $ya.ContainsKey($d)
}
function Item-ListaGrande([string]$cat) {
    $g = $script:Grandes[$cat]
    $n = $UrlListasUI[$cat]; if ($g -and $g.N -gt 0) { $n = $g.N }
    $t = 'Lista completa: ' + ('{0:N0}' -f $n) + ' páginas más (se actualiza sola cada semana)'
    if ($g -and $g.On) {
        if (Cat-ConCandado $cat) { $c = @($script:CandadosAct | Where-Object { [string]$_.Categoria -eq $cat -or ([string]$_.Nombre).ToLower() -eq $cat })[0]; return @{ T = $t; E = ('🔒 ' + (Texto-Candado $c)); C = $cAcentoSuave; M = $false; D = ('@lista:' + $cat) } }
        return @{ T = $t; E = 'Bloqueada'; C = $cAmarillo; M = $false; D = ('@lista:' + $cat) }
    }
    return @{ T = $t; E = 'Sin bloquear'; C = $cTexto2; M = $true; D = ('@lista:' + $cat) }
}
# Después de bloquear/desbloquear páginas sueltas, sigue con la lista completa si estaba marcada
function Aviso-BloqueoFallo {
    if (([int]$Sync.BloqueoFaltan -gt 0) -or ($Sync.HostsOk -eq $false)) {
        $det = [string]$Sync.HostsErr
        if (-not $det) { $det = '(sin mensaje de error; el bloqueo se escribió pero no quedó guardado)' }
        Mostrar-Aviso ('No se pudo guardar el bloqueo: no quedó escrito en el archivo del sistema donde se guardan las páginas bloqueadas.' + "`n`n" + 'Mensaje de Windows:' + "`n" + $det + "`n`n" + 'Suele ser un antivirus (que no sea el de Windows) protegiendo ese archivo. Sacale una foto a este cartel y pasámela así lo resuelvo.')
        return $true
    }
    return $false
}
function Seguir-ListaGrande([bool]$on) {
    $cat = $null
    if ($on) { $cat = $script:ListaOn; $script:ListaOn = $null } else { $cat = $script:ListaOff; $script:ListaOff = $null }
    if ($cat) { $null = Iniciar-Tarea $tListaGrande @{ Cat = $cat; On = $on; Nombre = $NombresCat[$cat] } { Cargar-Bloqueo } }
    else { Cargar-Bloqueo }
}
function Texto-Candado($c) {
    $v = Fecha-Candado $c
    if ($v -and $v -gt [DateTime]::Now) { $t = 'Hasta ' + $v.ToString('dd/MM/yyyy'); if ($c.Hash) { $t += ' + contraseña' }; return $t }
    return 'Con contraseña'
}
function Mapa-Candados {
    if ($null -ne $script:MapaCand) { return $script:MapaCand }
    $m = @{}
    foreach ($c in @($script:CandadosAct)) { foreach ($d in @($c.Dominios)) { if ($d) { $m[([string]$d).ToLower()] = $c } } }
    $script:MapaCand = $m
    return $m
}
function Item-Web([string]$d, $mapa) {
    $k = $d.ToLower()
    if ($mapa -and $mapa.ContainsKey($k)) { return @{ T = $d; E = ('🔒 ' + (Texto-Candado $mapa[$k])); C = $cAcentoSuave; M = $false; D = $d } }
    return @{ T = $d; E = 'Bloqueada'; C = $cAmarillo; M = $false; D = $d }
}

$capaCand = New-Object System.Windows.Forms.Panel
$capaCand.BackColor = $cLogFondo; $capaCand.Visible = $false
$cardCand = New-Object System.Windows.Forms.Panel
$cardCand.Size = New-Object System.Drawing.Size(580, 424)
$cardCand.BackColor = $cPanel
Doble-Buffer $cardCand
$cardCand.Add_Paint({ param($s, $e) Pintar-Tarjeta $s $e.Graphics })
$capaCand.Controls.Add($cardCand)
$form.Controls.Add($capaCand)
$lblCandTit = New-Texto 'Candados' 26 18 528 28 $fSub $cTexto
$cardCand.Controls.Add($lblCandTit)
$lblCandTxt = New-Texto '' 26 48 528 56 $fDesc $cTexto2
$cardCand.Controls.Add($lblCandTxt)
# Vista: lista de candados
$listaCand = New-ListaLinda $true 38 $fNormal 'No hay candados puestos. Tocá "Nuevo candado".'
$listaCand.Location = New-Object System.Drawing.Point(26, 108)
$listaCand.Size = New-Object System.Drawing.Size(528, 218)
$cardCand.Controls.Add($listaCand)
$btnCandNuevo = New-Boton 'Nuevo candado' 172 40 $true
$btnCandNuevo.Location = New-Object System.Drawing.Point(26, 358)
$cardCand.Controls.Add($btnCandNuevo)
$btnCandQuitar = New-Boton 'Quitar el marcado' 172 40
$btnCandQuitar.Location = New-Object System.Drawing.Point(204, 358)
$cardCand.Controls.Add($btnCandQuitar)
$btnCandCerrar = New-Boton 'Cerrar' 172 40
$btnCandCerrar.Location = New-Object System.Drawing.Point(382, 358)
$cardCand.Controls.Add($btnCandCerrar)
# Vista: nuevo candado
$lblCandQue = New-Texto 'Qué querés trabar' 26 108 528 20 $fNegrita $cTexto
$cardCand.Controls.Add($lblCandQue)
$segCandQue = New-Segmentos $cardCand 26 130 @(@{ Texto = 'Redes'; Valor = 'redes' }, @{ Texto = 'Videos'; Valor = 'videos' }, @{ Texto = 'Apuestas'; Valor = 'apuestas' }, @{ Texto = 'Adultos'; Valor = 'adultos' }, @{ Texto = 'Las marcadas'; Valor = 'marcadas' }) $null 34
$lblCandCuanto = New-Texto 'Por cuánto tiempo' 26 176 528 20 $fNegrita $cTexto
$cardCand.Controls.Add($lblCandCuanto)
$segCandDias = New-Segmentos $cardCand 26 198 @(@{ Texto = '1 día'; Valor = 1 }, @{ Texto = '7 días'; Valor = 7 }, @{ Texto = '30 días'; Valor = 30 }, @{ Texto = '90 días'; Valor = 90 }, @{ Texto = 'Sin fecha'; Valor = 0 }) $null 34
$lblCandClave = New-Texto 'Contraseña del candado (opcional)' 26 244 256 20 $fNegrita $cTexto
$cardCand.Controls.Add($lblCandClave)
$lblCandRep = New-Texto 'Repetila' 298 244 256 20 $fNegrita $cTexto
$cardCand.Controls.Add($lblCandRep)
$txtCand1 = New-Object System.Windows.Forms.TextBox
$txtCand2 = New-Object System.Windows.Forms.TextBox
foreach ($t in @($txtCand1, $txtCand2)) {
    $t.UseSystemPasswordChar = $true
    $t.BackColor = $cPanel2; $t.ForeColor = $cTexto; $t.BorderStyle = 'FixedSingle'
    $t.Font = New-Object System.Drawing.Font('Segoe UI', 12)
    $t.Width = 256
    $cardCand.Controls.Add($t)
}
$txtCand1.Location = New-Object System.Drawing.Point(26, 266)
$txtCand2.Location = New-Object System.Drawing.Point(298, 266)
$lblCandNota = New-Texto 'Si elegís "Sin fecha", la contraseña es obligatoria. Lo más seguro es que la elija otra persona y no te la diga.' 26 302 528 36 $fChica $cTexto2
$cardCand.Controls.Add($lblCandNota)
$lblCandErr = New-Texto '' 26 332 528 22 $fNegrita $cRojo
$cardCand.Controls.Add($lblCandErr)
$btnCandCancelar = New-Boton 'Volver' 256 40
$cardCand.Controls.Add($btnCandCancelar)
$btnCandPoner = New-Boton 'Poner candado' 256 40 $true
$cardCand.Controls.Add($btnCandPoner)
Segmentos-Marcar $segCandQue 'adultos'
Segmentos-Marcar $segCandDias 30
$script:ModoCand = 'lista'
$script:CandQuitar = $null

function Centrar-Cand {
    $cardCand.Left = [int](($capaCand.Width - $cardCand.Width) / 2)
    $cardCand.Top = [int][Math]::Max(0, ($capaCand.Height - $cardCand.Height) / 2)
}
function Llenar-ListaCand {
    Leer-CandadosUI
    $items = @()
    foreach ($c in $script:CandadosAct) { $items += , @{ T = ([string]$c.Nombre + '   ·   ' + @($c.Dominios).Count + ' páginas'); E = (Texto-Candado $c); C = $cAcentoSuave; M = $false; D = $c } }
    Lista-Poner $listaCand $items
}
function Mostrar-Cand([string]$modo) {
    $script:ModoCand = $modo
    $esLista = ($modo -eq 'lista'); $esNuevo = ($modo -eq 'nuevo'); $esQuitar = ($modo -eq 'quitar')
    foreach ($c in @($listaCand, $btnCandNuevo, $btnCandQuitar, $btnCandCerrar)) { $c.Visible = $esLista }
    foreach ($c in (@($lblCandQue, $lblCandCuanto, $lblCandRep, $txtCand2, $lblCandNota) + @($segCandQue.Botones) + @($segCandDias.Botones))) { $c.Visible = $esNuevo }
    foreach ($c in @($lblCandClave, $txtCand1, $btnCandCancelar, $btnCandPoner)) { $c.Visible = (-not $esLista) }
    $lblCandErr.Text = ''
    $txtCand1.Text = ''; $txtCand2.Text = ''
    if ($esLista) {
        $lblCandTit.Text = 'Candados'
        $lblCandTxt.Text = 'Las páginas con candado no se pueden desbloquear hasta que pase la fecha o se ponga su contraseña. Si alguien las desbloquea a mano, se vuelven a bloquear solas en menos de un minuto, aunque el programa esté cerrado.'
        $lblCandErr.Top = 330
        $cardCand.Height = 424
        Llenar-ListaCand
    } elseif ($esNuevo) {
        $lblCandTit.Text = 'Nuevo candado'
        $lblCandTxt.Text = 'Elegí qué páginas trabar y por cuánto tiempo. Se bloquean al instante. "Las marcadas" son las que marcaste en la lista de páginas.'
        $lblCandClave.Text = 'Contraseña del candado (opcional)'
        $lblCandClave.Top = 244; $lblCandClave.Width = 256
        $txtCand1.Top = 266; $txtCand1.Width = 256
        $lblCandErr.Top = 338
        $btnCandCancelar.Text = 'Volver'; $btnCandPoner.Text = 'Poner candado'
        $btnCandCancelar.Location = New-Object System.Drawing.Point(26, 366)
        $btnCandPoner.Location = New-Object System.Drawing.Point(298, 366)
        $cardCand.Height = 432
    } else {
        $lblCandTit.Text = 'Quitar candado: ' + [string]$script:CandQuitar.Nombre
        $lblCandTxt.Text = 'Escribí la contraseña de este candado. Las páginas siguen bloqueadas: después las podés desbloquear como siempre.'
        $lblCandClave.Text = 'Contraseña del candado'
        $lblCandClave.Top = 108; $lblCandClave.Width = 528
        $txtCand1.Top = 130; $txtCand1.Width = 528
        $lblCandErr.Top = 168
        $btnCandCancelar.Text = 'Volver'; $btnCandPoner.Text = 'Quitar candado'
        $btnCandCancelar.Location = New-Object System.Drawing.Point(26, 196)
        $btnCandPoner.Location = New-Object System.Drawing.Point(298, 196)
        $cardCand.Height = 262
    }
    $capaCand.Location = New-Object System.Drawing.Point(0, 0); $capaCand.Size = $form.ClientSize
    Centrar-Cand
    $capaCand.Visible = $true; $capaCand.BringToFront()
    if (-not $esLista) { [void]$txtCand1.Focus() }
}
$btnCandados.Add_Click({ Mostrar-Cand 'lista' })
$btnCandCerrar.Add_Click({ $capaCand.Visible = $false })
$btnCandNuevo.Add_Click({ Mostrar-Cand 'nuevo' })
$btnCandCancelar.Add_Click({ Mostrar-Cand 'lista' })
$btnCandQuitar.Add_Click({
    $sel = @(Lista-Marcadas $listaCand)
    if ($sel.Count -eq 0) { $lblCandErr.Text = 'Marcá el candado que quieras quitar.'; return }
    $c = $sel[0]
    $v = Fecha-Candado $c
    if ($v -and $v -gt [DateTime]::Now) { $lblCandErr.Text = 'Este candado no se puede quitar hasta el ' + $v.ToString('dd/MM/yyyy HH:mm') + ', ni con contraseña.'; return }
    $script:CandQuitar = $c
    Mostrar-Cand 'quitar'
})
$btnCandPoner.Add_Click({
    if ($script:ModoCand -eq 'quitar') {
        if (-not $txtCand1.Text) { $lblCandErr.Text = 'Escribí la contraseña.'; return }
        $arg = @{ Id = [string]$script:CandQuitar.Id; Clave = $txtCand1.Text }
        $capaCand.Visible = $false
        $null = Iniciar-Tarea $tCandadoQuitar $arg {
            $r = $Sync.Datos
            if ($r -and $r.Msg -eq 'clave') { Mostrar-Aviso 'Contraseña incorrecta. El candado sigue puesto.' }
            elseif (-not $r) { Mostrar-Aviso 'Windows no respondió. Probá de nuevo en un minuto.' }
            Cargar-Bloqueo
        }
        return
    }
    $que = [string]$segCandQue.Valor
    $dias = [int]$segCandDias.Valor
    if ($que -eq 'marcadas') { $doms = @(Lista-Marcadas $listaWebs); $nombre = [string]$doms.Count + ' páginas elegidas' }
    else { $doms = @($ListasRapidas[$que]); $nombre = $NombresCat[$que] }
    if ($doms.Count -eq 0) { $lblCandErr.Text = 'Primero marcá páginas en la lista, o elegí una categoría.'; return }
    if ($txtCand1.Text -ne $txtCand2.Text) { $lblCandErr.Text = 'Las dos contraseñas no son iguales.'; return }
    if ($txtCand1.Text -and $txtCand1.Text.Length -lt 4) { $lblCandErr.Text = 'La contraseña tiene que tener al menos 4 caracteres.'; return }
    if ($dias -eq 0 -and -not $txtCand1.Text) { $lblCandErr.Text = 'Con "Sin fecha" hace falta una contraseña.'; return }
    $cat = $que; if ($que -eq 'marcadas') { $cat = '' }
    $arg = @{ Nombre = $nombre; Categoria = $cat; Dominios = $doms; Dias = $dias; Clave = $txtCand1.Text }
    $capaCand.Visible = $false
    $null = Iniciar-Tarea $tCandadoCrear $arg {
        if (-not ($Sync.Datos -and $Sync.Datos.Ok)) { Mostrar-Aviso 'Las páginas quedaron bloqueadas, pero el candado no se pudo guardar. Probá de nuevo en un minuto.' }
        Cargar-Bloqueo
    }
})
$form.Add_KeyDown({ param($s, $e) if ($capaCand.Visible -and $e.KeyCode -eq 'Escape') { $capaCand.Visible = $false } })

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
    $tira = New-Object System.Windows.Forms.Panel
    $tira.Width = 4
    $tira.BackColor = $cAcentoSuave
    $tira.Visible = $false
    $p.Controls.Add($tira)
    $script:Desp[$p.GetHashCode()] = @{ P = $p; Off = 0; Barra = $tira }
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
    try { $reloj.Stop() } catch {}
    try { $relojLento.Stop() } catch {}
    try { $icono.Visible = $false; $icono.Dispose() } catch {}
})

function Modulo-PC { $form }
Export-ModuleMember -Function 'Modulo-PC'
