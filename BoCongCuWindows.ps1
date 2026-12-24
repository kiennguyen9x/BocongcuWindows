<#
    Bo Cong Cu Windows
    - Tab Cai dat   : tai truc tiep tu trang chu cua hang va cai dat
    - Tab Go cai dat: mo cac cong cu go cai dat co san cua Windows
    - Tab He thong  : dat lai gio, khoi phuc file hosts, cong cu sua loi Windows
    Chay bang file "ChayBoCongCu.bat" (tu dong xin quyen Administrator).
#>
param([switch]$NoElevate)
$AppVersion = '1.0.1'
# Dia chi file thong tin phien ban (xem file version.json mau trong thu muc cong cu)
$UpdateUrl  = 'https://blogchiasekienthuc.com/bocongcuwindows/version.json'
# Bai viet gioi thieu cong cu (trang tai ve chinh thuc)
$ToolPageUrl = 'https://blogchiasekienthuc.com/thu-thuat-hay/bo-cong-cu-windows.html'

# ------------------------------------------------------------------
# Tu nang quyen Administrator
# ------------------------------------------------------------------
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
$isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
# Khi chay tu file BoCongCuWindows.exe: trinh khoi chay truyen duong dan file exe qua bien moi truong
$LauncherExe = $env:BOCONGCU_EXE
if ($LauncherExe -and -not (Test-Path -LiteralPath $LauncherExe)) { $LauncherExe = $null }
# Don ban exe cu con sot lai sau khi tu cap nhat
if ($LauncherExe) { Remove-Item -LiteralPath "$LauncherExe.old" -Force -ErrorAction SilentlyContinue }
if (-not $isAdmin -and -not $NoElevate) {
    try {
        if ($LauncherExe) { Start-Process $LauncherExe -Verb RunAs }
        else { Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`"" }
    } catch { }
    exit
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
# Man hinh do phan giai cao (Surface, laptop 4K - Windows phong to 150-200%):
# giao dien duoc thiet ke theo 96 DPI, nen de Windows tu phong to CA cua so cho dong deu
# (che do "GDI scaled" cua Windows 10 1809+ giu chu net). Neu tu phong to chu ma khong phong to khung
# thi chu bi cat / vo giao dien.
$script:DpiMode = 'mac dinh'
try {
    Add-Type -Namespace Native -Name Dpi -MemberDefinition '[DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);'
    # -5 = UNAWARE_GDISCALED (Win10 1809+), -1 = UNAWARE (Win10 1607+)
    if ([Native.Dpi]::SetThreadDpiAwarenessContext([IntPtr](-5)) -ne [IntPtr]::Zero) { $script:DpiMode = 'GDI scaled' }
    elseif ([Native.Dpi]::SetThreadDpiAwarenessContext([IntPtr](-1)) -ne [IntPtr]::Zero) { $script:DpiMode = 'unaware' }
} catch { }
try {
    Add-Type -Namespace Native -Name Wall -MemberDefinition '[DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern bool SystemParametersInfo(int uAction, int uParam, string lpvParam, int fuWinIni);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);
[DllImport("user32.dll", EntryPoint = "SendMessageW")] public static extern IntPtr SendMessageInt(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);'
} catch { }
[Windows.Forms.Application]::EnableVisualStyles()

# ------------------------------------------------------------------
# Trang thai dung chung giua giao dien va luong chay nen
# ------------------------------------------------------------------
$sync = [hashtable]::Synchronized(@{})
$sync.Log      = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$sync.Jobs     = New-Object 'System.Collections.Concurrent.ConcurrentQueue[object]'
$sync.Progress = 0
$sync.Busy     = $false
$sync.Current  = ''
$sync.Stop     = $false

# ------------------------------------------------------------------
# Luong chay nen: tai file + cai dat (khong lam treo giao dien)
# ------------------------------------------------------------------
$worker = {
    param($sync)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
    $UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36'
    $DL = Join-Path $env:TEMP 'BoCongCuWindows'
    New-Item -ItemType Directory -Force -Path $DL | Out-Null

    function Write-Log([string]$m) { $sync.Log.Enqueue(('[{0:HH:mm:ss}] {1}' -f (Get-Date), $m)) }

    # Mo link web (giong Open-Url o giao dien): qua Explorer truoc, roi lien ket mac dinh, roi trinh duyet pho bien
    function Open-Url([string]$url) {
        if ($url -notmatch '^https?://') { return }
        try { Start-Process -FilePath (Join-Path $env:windir 'explorer.exe') -ArgumentList "`"$url`"" -ErrorAction Stop; return } catch { }
        try { Start-Process -FilePath $url -ErrorAction Stop; return } catch { }
        foreach ($b in @((Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'), (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'), (Join-Path $env:ProgramFiles 'Mozilla Firefox\firefox.exe'))) {
            if (Test-Path -LiteralPath $b) { try { Start-Process -FilePath $b -ArgumentList "`"$url`"" -ErrorAction Stop; return } catch { } }
        }
        Write-Log "  Không mở được trình duyệt - hãy tự mở link: $url"
    }

    function Resolve-Link($page, $pattern, $base) {
        try {
            $wc = New-Object Net.WebClient
            $wc.Headers['User-Agent'] = $UA
            $html = $wc.DownloadString($page)
            $m = [regex]::Match($html, $pattern)
            if ($m.Success) {
                $u = $m.Groups[1].Value
                if ($u -notmatch '^https?://') { $u = $base.TrimEnd('/') + '/' + $u.TrimStart('/') }
                return $u
            }
        } catch { Write-Log "Không đọc được trang tải: $($_.Exception.Message)" }
        return $null
    }

    function Get-Download([string]$url) {
        New-Item -ItemType Directory -Force -Path $DL | Out-Null
        Write-Log "Đang tải: $url"
        $req = [Net.HttpWebRequest]::Create($url)
        $req.UserAgent = $UA
        $req.AllowAutoRedirect = $true
        $req.Timeout = 60000
        $resp = $req.GetResponse()
        $name = $null
        $cd = $resp.Headers['Content-Disposition']
        if ($cd -and $cd -match 'filename="?([^";]+)"?') { $name = $matches[1] }
        if (-not $name) { $name = [Uri]::UnescapeDataString([IO.Path]::GetFileName($resp.ResponseUri.AbsolutePath)) }
        if (-not $name -or $name -notmatch '\.') { $name = 'setup.exe' }
        $name = $name -replace '[\\/:*?"<>|]', '_'
        $path = Join-Path $DL $name
        $total = $resp.ContentLength
        $in = $resp.GetResponseStream()
        $out = [IO.File]::Create($path)
        $buf = New-Object byte[] 262144
        $done = 0; $last = -2
        try {
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $out.Write($buf, 0, $n)
                $done += $n
                if ($total -gt 0) {
                    $p = [int](100 * $done / $total)
                    if ($p -ne $last) { $sync.Progress = $p; $last = $p }
                } else { $sync.Progress = -1 }
            }
        } finally { $out.Close(); $in.Close(); $resp.Close() }
        Write-Log ('Đã tải xong: {0} ({1:N1} MB)' -f $name, ($done / 1MB))
        try { Unblock-File -Path $path } catch { }
        return $path
    }

    function Start-AndWait($file, $arguments, $workDir) {
        $sp = @{ FilePath = $file; PassThru = $true }
        if ($arguments) { $sp.ArgumentList = $arguments }
        if ($workDir)   { $sp.WorkingDirectory = $workDir }
        $p = Start-Process @sp
        $p.WaitForExit()
        return $p.ExitCode
    }

    function New-Shortcut($target, $name) {
        $shell = New-Object -ComObject WScript.Shell
        foreach ($dir in @([Environment]::GetFolderPath('CommonDesktopDirectory'), [Environment]::GetFolderPath('CommonPrograms'))) {
            $lnk = $shell.CreateShortcut((Join-Path $dir "$name.lnk"))
            $lnk.TargetPath = $target
            $lnk.WorkingDirectory = Split-Path $target
            $lnk.Save()
        }
    }

    # Hoi nguoi dung tu luong nen: giao dien hien hop thoai Yes/No va tra ket qua ve day
    function Ask-User([string]$msg) {
        $sync.AskResult = $null; $sync.AskMsg = $msg; $sync.Ask = $true
        while ($null -eq $sync.AskResult -and -not $sync.Stop) { Start-Sleep -Milliseconds 200 }
        return ($sync.AskResult -eq 'Yes')
    }

    # (1) Kiem tra chu ky so: chan file khong co chu ky hop le; hoi lai neu nha phat hanh khac du kien
    function Test-Signature([string]$file, [string]$signer) {
        $sig = Get-AuthenticodeSignature -FilePath $file
        $cn = ''
        if ($sig.SignerCertificate) { $cn = $sig.SignerCertificate.GetNameInfo([Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $false) }
        if ($sig.Status -ne 'Valid') {
            Write-Log "  ✗ CHỮ KÝ SỐ KHÔNG HỢP LỆ ($($sig.Status)) - đã chặn cài đặt để bảo vệ máy tính."
            Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
            return $false
        }
        if ($signer -and ($cn -notmatch $signer)) {
            Write-Log "  ! Chữ ký số hợp lệ nhưng nhà phát hành là '$cn' (khác dự kiến)."
            if (-not (Ask-User "File cài đặt có chữ ký số hợp lệ, nhưng nhà phát hành là:`n`n     $cn`n`nkhác với nhà phát hành dự kiến. Có thể hãng đã đổi tên công ty, hoặc file không phải bản chính thức.`n`nVẫn tiếp tục cài đặt?")) {
                Write-Log '  Đã hủy cài đặt theo lựa chọn của bạn.'
                Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
                return $false
            }
        } else {
            Write-Log "  ✓ Chữ ký số hợp lệ - nhà phát hành: $cn"
        }
        return $true
    }

    # (7) Du phong: cai qua winget (kho phan mem chinh thuc cua Microsoft) khi link cua hang loi
    function Install-ViaWinget($job) {
        if (-not $job.Winget) { return $false }
        $wg = Get-Command winget.exe -ErrorAction SilentlyContinue
        if (-not $wg) { Write-Log '  Máy chưa có winget (App Installer) nên không dùng được phương án dự phòng.'; return $false }
        $sync.Progress = -1
        Write-Log "  Chuyển sang phương án dự phòng: cài qua winget ($($job.Winget))..."
        $code = Start-AndWait $wg.Source "install --id $($job.Winget) -e --silent --accept-package-agreements --accept-source-agreements --disable-interactivity" $null
        if ($code -eq 0) { Write-Log "HOÀN TẤT: $($job.Name) (cài qua winget)"; return $true }
        Write-Log "  winget kết thúc với mã $code"
        return $false
    }

    # (2) Tao diem khoi phuc he thong truoc thao tac lon; tra ve $false neu nguoi dung chon dung lai
    function New-RestorePoint([string]$desc) {
        Write-Log 'Đang tạo điểm khôi phục hệ thống (có thể mất 1-2 phút)...'
        $sync.Progress = -1
        try {
            # Windows mac dinh chi cho tao 1 diem khoi phuc moi 24 gio - bo gioi han nay
            Set-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' -Name SystemRestorePointCreationFrequency -Value 0 -Type DWord -ErrorAction SilentlyContinue
            try { Enable-ComputerRestore -Drive "$env:SystemDrive\" -ErrorAction Stop } catch { }
            Checkpoint-Computer -Description "BoCongCu: $desc" -RestorePointType MODIFY_SETTINGS -ErrorAction Stop
            Write-Log "  ✓ Đã tạo điểm khôi phục: BoCongCu: $desc"
            return $true
        } catch {
            Write-Log "  ! Không tạo được điểm khôi phục: $($_.Exception.Message)"
            return (Ask-User "Không tạo được điểm khôi phục hệ thống:`n$($_.Exception.Message)`n`nVẫn tiếp tục '$desc' mà không có điểm khôi phục?")
        }
    }

    function Start-ToolJob($job) {
        switch ($job.Kind) {

            'RestorePoint' {
                [void](New-RestorePoint 'Tạo thủ công')
            }

            'RunCmd' {
                if ($job.RestorePoint -and -not (New-RestorePoint $job.Name)) { Write-Log 'Đã hủy.'; return }
                Start-Process -FilePath $job.File -ArgumentList $job.Args
                Write-Log "Đã mở: $($job.Name)"
            }

            'Exe' {
                $url = $job.Url
                if ($job.Page) {
                    $found = Resolve-Link $job.Page $job.Pattern $job.Base
                    if ($found) { $url = $found } else { Write-Log 'Dùng link dự phòng.' }
                }
                try { $file = Get-Download $url }
                catch {
                    Write-Log "Không tải được từ trang của hãng: $($_.Exception.Message)"
                    if (Install-ViaWinget $job) { return }
                    if ($job.OpenOnFail) { Write-Log "Mở trang tải chính thức: $($job.OpenOnFail)"; Open-Url $job.OpenOnFail }
                    return
                }
                if (-not (Test-Signature $file $job.Signer)) {
                    [void](Install-ViaWinget $job)
                    return
                }
                $sync.Progress = -1
                if ($job.Args) { Write-Log "Đang cài đặt $($job.Name) (chế độ tự động)..." }
                else { Write-Log "Đang mở trình cài đặt $($job.Name), vui lòng làm theo hướng dẫn trên màn hình..." }
                $code = Start-AndWait $file $job.Args $null
                if ($code -eq 0 -or $null -eq $code) { Write-Log "HOÀN TẤT: $($job.Name)" }
                else { Write-Log "Trình cài đặt $($job.Name) kết thúc với mã $code" }
            }

            'Portable' {
                try { $zip = Get-Download $job.Url }
                catch {
                    Write-Log "Không tải được từ trang của hãng: $($_.Exception.Message)"
                    [void](Install-ViaWinget $job)
                    return
                }
                $sync.Progress = -1
                $dest = Join-Path $env:ProgramFiles $job.Folder
                Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($dest, [StringComparison]::OrdinalIgnoreCase) } | Stop-Process -Force -ErrorAction SilentlyContinue
                Start-Sleep -Milliseconds 500
                Write-Log "Giải nén vào $dest"
                New-Item -ItemType Directory -Force -Path $dest | Out-Null
                Expand-Archive -Path $zip -DestinationPath $dest -Force
                $exe = Get-ChildItem -Path $dest -Recurse -Filter $job.Exe -ErrorAction SilentlyContinue | Select-Object -First 1
                if (-not $exe) { $exe = Get-ChildItem -Path $dest -Recurse -Filter *.exe | Where-Object { $_.Name -notmatch 'unins|update|evkau' } | Select-Object -First 1 }
                if (-not $exe) { Write-Log 'Không tìm thấy file chạy sau khi giải nén.'; return }
                New-Shortcut $exe.FullName $job.Name
                Write-Log 'Đã tạo lối tắt trên Desktop và Start Menu.'
                Start-Process $exe.FullName
                Write-Log "HOÀN TẤT: $($job.Name)"
            }

            'Office' {
                $odt = Join-Path $DL ('Office_' + $job.Product)
                New-Item -ItemType Directory -Force -Path $odt | Out-Null
                $setup = Get-Download 'https://officecdn.microsoft.com/pr/wsus/setup.exe'
                if (-not (Test-Signature $setup '^Microsoft Corporation$')) { return }
                Move-Item -Path $setup -Destination (Join-Path $odt 'setup.exe') -Force
                $xml = @"
<Configuration>
  <Add OfficeClientEdition="64" Channel="$($job.Channel)">
    <Product ID="$($job.Product)">
      <Language ID="MatchOS" />
      <Language ID="en-us" />
      <ExcludeApp ID="Groove" />
      <ExcludeApp ID="Lync" />
    </Product>
  </Add>
  <Property Name="AUTOACTIVATE" Value="0" />
  <Updates Enabled="TRUE" />
  <Display Level="Full" AcceptEULA="TRUE" />
</Configuration>
"@
                Set-Content -Path (Join-Path $odt 'config.xml') -Value $xml -Encoding UTF8
                $sync.Progress = -1
                Write-Log "Đang cài $($job.Name) từ máy chủ Microsoft (có thể mất 10-40 phút tùy tốc độ mạng)..."
                $code = Start-AndWait (Join-Path $odt 'setup.exe') '/configure config.xml' $odt
                if ($code -eq 0) { Write-Log "HOÀN TẤT: $($job.Name). Hãy mở Word/Excel và đăng nhập/nhập key bản quyền để kích hoạt." }
                else { Write-Log "Office Deployment Tool kết thúc với mã $code" }
            }

            'Store' {
                $sync.Progress = -1
                $wg = Get-Command winget.exe -ErrorAction SilentlyContinue
                $ok = $false
                if ($wg) {
                    Write-Log "Đang cài $($job.Name) từ Microsoft Store (winget)..."
                    $code = Start-AndWait $wg.Source "install --id $($job.StoreId) --source msstore --accept-package-agreements --accept-source-agreements" $null
                    if ($code -eq 0) { $ok = $true; Write-Log "HOÀN TẤT: $($job.Name)" }
                    else { Write-Log "winget kết thúc với mã $code" }
                }
                if (-not $ok) {
                    Write-Log "Mở trang $($job.Name) trên Microsoft Store, bấm 'Tải/Get' để cài."
                    Start-Process "ms-windows-store://pdp/?ProductId=$($job.StoreId)"
                }
            }

            'AutodeskClean' {
                $sync.Progress = -1
                $dry = [bool]$job.DryRun
                if ($dry) { Write-Log '*** CHẾ ĐỘ MÔ PHỎNG: chỉ liệt kê, KHÔNG xóa gì ***' }
                elseif (-not (New-RestorePoint 'Trước khi gỡ sạch Autodesk')) { Write-Log 'Đã hủy.'; return }
                function Invoke-Step([string]$desc, [scriptblock]$act) {
                    if ($dry) { Write-Log "  [mô phỏng] $desc"; return }
                    try { & $act; Write-Log "  $desc" } catch { Write-Log "  (bỏ qua) $desc - $($_.Exception.Message)" }
                }
                $adskProc = '^(acad|revit|3dsmax|maya|inventor|navisworks|roamer|AdskLicensing|AdskAccess|AdAppMgr|AdskIdentityManager|AutodeskDesktopApp|GenuineService|ADPClientService|AdSSO|AdODIS|Installer)'

                # 1. Dong ung dung va dung dich vu Autodesk
                Write-Log '[1/9] Đóng ứng dụng và dừng dịch vụ Autodesk...'
                Get-Process -ErrorAction SilentlyContinue | Where-Object { ($_.Path -and $_.Path -match '\\Autodesk( Shared)?\\') -or ($_.Name -match $adskProc -and $_.Path -match 'Autodesk') } | ForEach-Object {
                    $pr = $_; Invoke-Step "Đóng tiến trình $($pr.Name)" { Stop-Process -Id $pr.Id -Force -ErrorAction Stop }
                }
                $svcs = @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match 'Autodesk|Adsk' -or $_.PathName -match '\\Autodesk( Shared)?\\' })
                foreach ($s in $svcs) { $sv = $s; Invoke-Step "Dừng dịch vụ $($sv.DisplayName)" { Stop-Service -Name $sv.Name -Force -ErrorAction SilentlyContinue } }

                # 2. Go cai dat tung san pham (san pham truoc, dich vu ban quyen/nen tang sau)
                Write-Log '[2/9] Gỡ cài đặt các sản phẩm Autodesk...'
                $uninstPaths = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
                $entries = @(Get-ItemProperty $uninstPaths -ErrorAction SilentlyContinue | Where-Object { $_.Publisher -like 'Autodesk*' -or $_.DisplayName -like 'Autodesk*' })
                $late = 'Licensing|Genuine|Access|Identity|Single Sign|Desktop App|App Manager|ODIS|Featured Apps|CER'
                $ordered = @($entries | Where-Object { $_.DisplayName -notmatch $late }) + @($entries | Where-Object { $_.DisplayName -match $late })
                $msiGuids = New-Object System.Collections.ArrayList
                foreach ($e in $ordered) {
                    $name = $e.DisplayName; $us = [string]$e.UninstallString; $qs = [string]$e.QuietUninstallString
                    $guid = $null
                    if ($e.PSChildName -match '^\{[0-9A-Fa-f-]{36}\}$') { $guid = $e.PSChildName }
                    elseif ($us -match '(?i)msiexec.*?(\{[0-9A-F-]{36}\})') { $guid = $matches[1] }
                    if ($guid) { [void]$msiGuids.Add($guid) }
                    if ($guid -and ($e.WindowsInstaller -eq 1 -or $us -match '(?i)msiexec')) {
                        $file = 'msiexec.exe'; $arg = "/x $guid /qn /norestart"
                    } elseif ($qs) {
                        $file = 'cmd.exe'; $arg = "/c `"$qs`""
                    } elseif ($us -match '(?i)AdODIS\\V1\\Installer\.exe') {
                        $file = 'cmd.exe'; $arg = "/c `"$us -q`""
                    } elseif ($us -match '(?i)\\uninstall\.exe"?$') {
                        $file = 'cmd.exe'; $arg = "/c `"$us --mode unattended`""
                    } elseif ($us) {
                        $file = 'cmd.exe'; $arg = "/c `"$us`""
                    } else { continue }
                    if ($dry) { Write-Log "  [mô phỏng] Gỡ: $name  ->  $file $arg"; continue }
                    Write-Log "  Đang gỡ: $name"
                    try {
                        $p = Start-Process -FilePath $file -ArgumentList $arg -PassThru -WindowStyle Hidden
                        if (-not $p.WaitForExit(900000)) { $p.Kill(); Write-Log "    Quá 15 phút, bỏ qua: $name" }
                        else { Write-Log "    Mã kết thúc: $($p.ExitCode)" }
                    } catch { Write-Log "    Lỗi: $($_.Exception.Message)" }
                }
                if ($entries.Count -eq 0) { Write-Log '  Không tìm thấy sản phẩm Autodesk nào trong danh sách cài đặt.' }

                # 3. Go dich vu ban quyen (thuong bi an khoi danh sach) + xoa dich vu con sot
                Write-Log '[3/9] Gỡ dịch vụ bản quyền và xóa dịch vụ Autodesk còn sót...'
                $licUn = Join-Path ${env:ProgramFiles(x86)} 'Common Files\Autodesk Shared\AdskLicensing\uninstall.exe'
                if (Test-Path $licUn) {
                    Invoke-Step 'Gỡ Autodesk Desktop Licensing Service' {
                        $p = Start-Process -FilePath $licUn -ArgumentList '--mode unattended' -PassThru -WindowStyle Hidden
                        if (-not $p.WaitForExit(600000)) { $p.Kill() }
                    }
                }
                $svcs = @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match 'Autodesk|Adsk' -or $_.PathName -match '\\Autodesk( Shared)?\\' })
                foreach ($s in $svcs) { $sv = $s; Invoke-Step "Xóa dịch vụ $($sv.DisplayName)" { Stop-Service -Name $sv.Name -Force -ErrorAction SilentlyContinue; & sc.exe delete $sv.Name | Out-Null } }

                # 4. Tac vu hen gio
                Write-Log '[4/9] Xóa tác vụ hẹn giờ (Task Scheduler) của Autodesk...'
                Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskPath -match 'Autodesk' -or $_.TaskName -match 'Autodesk|Adsk' } | ForEach-Object {
                    $tk = $_; Invoke-Step "Xóa tác vụ $($tk.TaskPath)$($tk.TaskName)" { Unregister-ScheduledTask -TaskName $tk.TaskName -TaskPath $tk.TaskPath -Confirm:$false -ErrorAction Stop }
                }

                # 5. Tuong lua: ban crack thuong chan Autodesk bang firewall
                Write-Log '[5/9] Xóa quy tắc tường lửa liên quan đến Autodesk...'
                $rules = @()
                $rules += @(Get-NetFirewallRule -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match '(?i)autodesk|adsk|autocad|revit|3ds ?max|maya|inventor|civil ?3d|navisworks' })
                $rules += @(Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue | Where-Object { $_.Program -match '(?i)\\Autodesk( Shared)?\\' } | Get-NetFirewallRule -ErrorAction SilentlyContinue)
                $rules | Sort-Object Name -Unique | ForEach-Object {
                    $ru = $_; Invoke-Step "Xóa quy tắc tường lửa: $($ru.DisplayName)" { Remove-NetFirewallRule -Name $ru.Name -ErrorAction Stop }
                }

                # 6. File hosts: bo cac dong chan may chu Autodesk
                Write-Log '[6/9] Kiểm tra file hosts...'
                $hosts = Join-Path $env:windir 'System32\drivers\etc\hosts'
                if (Test-Path $hosts) {
                    $lines = @(Get-Content -Path $hosts -ErrorAction SilentlyContinue)
                    $bad = @($lines | Where-Object { $_ -notmatch '^\s*#' -and $_ -match '(?i)autodesk|adsk' })
                    if ($bad.Count -gt 0) {
                        foreach ($bl in $bad) { Write-Log "  Dòng chặn Autodesk: $($bl.Trim())" }
                        Invoke-Step "Xóa $($bad.Count) dòng chặn Autodesk khỏi file hosts (đã sao lưu)" {
                            Copy-Item $hosts ("$hosts.bak_{0:yyyyMMdd_HHmmss}" -f (Get-Date)) -Force
                            (Get-Item $hosts -Force).Attributes = 'Normal'
                            $keep = @($lines | Where-Object { -not ($_ -notmatch '^\s*#' -and $_ -match '(?i)autodesk|adsk') })
                            [IO.File]::WriteAllLines($hosts, [string[]]$keep, [Text.Encoding]::ASCII)
                            & ipconfig.exe /flushdns | Out-Null
                        }
                    } else { Write-Log '  Không có dòng nào chặn Autodesk.' }
                }

                # 7. File ban quyen FLEXnet + thu muc
                Write-Log '[7/9] Xóa file bản quyền và thư mục Autodesk...'
                Get-ChildItem -Path (Join-Path $env:ProgramData 'FLEXnet') -Filter 'adsk*' -Force -ErrorAction SilentlyContinue | ForEach-Object {
                    $fx = $_; Invoke-Step "Xóa $($fx.FullName)" { Remove-Item -LiteralPath $fx.FullName -Force -ErrorAction Stop }
                }
                $dirs = @(
                    (Join-Path $env:ProgramFiles 'Autodesk'),
                    (Join-Path $env:ProgramFiles 'Common Files\Autodesk Shared'),
                    (Join-Path ${env:ProgramFiles(x86)} 'Autodesk'),
                    (Join-Path ${env:ProgramFiles(x86)} 'Common Files\Autodesk Shared'),
                    (Join-Path $env:ProgramData 'Autodesk'),
                    (Join-Path $env:SystemDrive 'Autodesk')
                )
                $profileRoot = Split-Path $env:PUBLIC
                Get-ChildItem -Path $profileRoot -Directory -Force -ErrorAction SilentlyContinue | Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } | ForEach-Object {
                    $dirs += (Join-Path $_.FullName 'AppData\Local\Autodesk')
                    $dirs += (Join-Path $_.FullName 'AppData\Roaming\Autodesk')
                }
                foreach ($d in $dirs) {
                    if (Test-Path -LiteralPath $d) { $dd = $d; Invoke-Step "Xóa thư mục $dd" { Remove-Item -LiteralPath $dd -Recurse -Force -ErrorAction Stop } }
                }
                Invoke-Step 'Dọn thư mục %TEMP%' {
                    Get-ChildItem -Path $env:TEMP -Force -ErrorAction SilentlyContinue | Where-Object { $_.FullName -ne $DL } | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                }

                # 8. Registry
                Write-Log '[8/9] Xóa khóa Registry của Autodesk...'
                $keys = @('HKLM:\SOFTWARE\Autodesk', 'HKLM:\SOFTWARE\WOW6432Node\Autodesk')
                Get-ChildItem -Path 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -notmatch '_Classes$' } | ForEach-Object {
                    $keys += "Registry::HKEY_USERS\$($_.PSChildName)\Software\Autodesk"
                }
                # Dang ky MSI con sot (gay loi "da cai dat" khi cai ban moi)
                foreach ($g in ($msiGuids | Select-Object -Unique)) {
                    $h = $g.Trim('{', '}').Replace('-', '')
                    $rev = { param($s) -join ($s.ToCharArray()[($s.Length - 1)..0]) }
                    $packed = (& $rev $h.Substring(0, 8)) + (& $rev $h.Substring(8, 4)) + (& $rev $h.Substring(12, 4))
                    for ($i = 16; $i -lt 32; $i += 2) { $packed += $h.Substring($i + 1, 1) + $h.Substring($i, 1) }
                    $keys += "HKLM:\SOFTWARE\Classes\Installer\Products\$packed"
                    $keys += "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Installer\UserData\S-1-5-18\Products\$packed"
                }
                # Muc go cai dat con sot trong danh sach Programs and Features
                Get-ItemProperty $uninstPaths -ErrorAction SilentlyContinue | Where-Object { $_.Publisher -like 'Autodesk*' -or $_.DisplayName -like 'Autodesk*' } | ForEach-Object { $keys += $_.PSPath }
                foreach ($k in ($keys | Select-Object -Unique)) {
                    if (Test-Path -LiteralPath $k) { $kk = $k; Invoke-Step "Xóa khóa $($kk -replace '^.*::','' -replace '^Microsoft\.PowerShell\.Core\\Registry::','')" { Remove-Item -LiteralPath $kk -Recurse -Force -ErrorAction Stop } }
                }

                # 9. Ket thuc
                # 9. Kiem tra lai nhung gi con sot
                Write-Log '[9/9] Kiểm tra lại...'
                if ($dry) { Write-Log '*** Kết thúc mô phỏng - chưa có gì bị xóa ***'; return }
                $left = New-Object System.Collections.ArrayList
                Get-ItemProperty $uninstPaths -ErrorAction SilentlyContinue | Where-Object { ($_.Publisher -like 'Autodesk*' -or $_.DisplayName -like 'Autodesk*') -and $_.DisplayName } | ForEach-Object { [void]$left.Add("Phần mềm: $($_.DisplayName)") }
                Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match 'Autodesk|Adsk' -or $_.PathName -match '\\Autodesk( Shared)?\\' } | ForEach-Object { [void]$left.Add("Dịch vụ: $($_.DisplayName)") }
                foreach ($d in $dirs) { if (Test-Path -LiteralPath $d) { [void]$left.Add("Thư mục: $d") } }
                foreach ($k in @('HKLM:\SOFTWARE\Autodesk', 'HKLM:\SOFTWARE\WOW6432Node\Autodesk')) { if (Test-Path $k) { [void]$left.Add("Registry: $k") } }
                if ($left.Count -eq 0) {
                    Write-Log 'HOÀN TẤT: Đã gỡ sạch Autodesk. HÃY KHỞI ĐỘNG LẠI MÁY trước khi cài phiên bản Autodesk có bản quyền.'
                } else {
                    Write-Log "CHƯA SẠCH HOÀN TOÀN - còn $($left.Count) mục:"
                    foreach ($x in $left) { Write-Log "  - $x" }
                    Write-Log 'Hãy KHỞI ĐỘNG LẠI MÁY rồi chạy "Gỡ sạch Autodesk" thêm 1 lần. Xem thêm: nút "Gỡ chưa sạch? Xem gợi ý".'
                    $sync.ShowAdskTips = $true
                }
            }

            'License' {
                $sync.Progress = -1
                $slmgr = Join-Path $env:windir 'System32\slmgr.vbs'
                function Invoke-Script([string]$vbs, [string]$arguments) {
                    $out = & cscript.exe //nologo $vbs $arguments.Split(' ') 2>&1
                    foreach ($l in $out) { $s = "$l".Trim(); if ($s) { Write-Log "    $s" } }
                    return ($out -join "`n")
                }
                function Get-Ospp {
                    $list = @()
                    foreach ($b in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
                        foreach ($v in 'Office16', 'Office15', 'Office14') {
                            $p = Join-Path $b "Microsoft Office\$v\OSPP.VBS"
                            if (Test-Path $p) { $list += $p }
                        }
                    }
                    return $list
                }
                function Remove-OfficeKeys {
                    $ospps = @(Get-Ospp)
                    if ($ospps.Count -eq 0) { Write-Log '  Không tìm thấy OSPP.VBS (máy chưa cài Office 2010-2021/365 dạng MSI/Click-to-Run).'; return }
                    $removed = 0
                    foreach ($o in $ospps) {
                        Write-Log "  Đọc thông tin bản quyền: $o"
                        $st = Invoke-Script $o '/dstatus'
                        $keys = @([regex]::Matches($st, 'Last 5 characters of installed product key:\s*([A-Z0-9]{5})') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
                        foreach ($k in $keys) {
                            Write-Log "  Xóa key Office có đuôi: $k"
                            [void](Invoke-Script $o "/unpkey:$k")
                            $removed++
                        }
                    }
                    if ($removed -eq 0) { Write-Log '  Không có key Office nào đang được cài (có thể bạn đang dùng tài khoản Microsoft 365).' }
                    else { Write-Log "  Đã xóa $removed key Office." }
                }

                if ($job.Action -in 'WinRemove1', 'WinRemove2', 'OfficeRemove1', 'OfficeRemove2') {
                    if (-not (New-RestorePoint "Trước khi $($job.Name)")) { Write-Log 'Đã hủy.'; return }
                }
                switch ($job.Action) {
                    'OfficeStatus' {
                        Write-Log 'Thông tin bản quyền Office:'
                        $ospps = @(Get-Ospp)
                        if ($ospps.Count -eq 0) { Write-Log '  Không tìm thấy OSPP.VBS - máy chưa cài Office hoặc Office dạng Microsoft Store.' }
                        foreach ($o in $ospps) { [void](Invoke-Script $o '/dstatus') }
                    }
                    'OfficeRemove1' {
                        Write-Log 'XÓA KEY OFFICE - Cách 1 (gỡ key bằng OSPP.VBS):'
                        Remove-OfficeKeys
                        Write-Log 'HOÀN TẤT. Mở Word/Excel để nhập key mới, hoặc dùng nút "Nhập key Office mới".'
                    }
                    'OfficeRemove2' {
                        Write-Log 'XÓA KEY OFFICE - Cách 2 (xóa sạch giấy phép, tài khoản và KMS):'
                        foreach ($pn in 'WINWORD', 'EXCEL', 'POWERPNT', 'OUTLOOK', 'ONENOTE', 'MSACCESS', 'MSPUB', 'VISIO', 'WINPROJ', 'lync', 'Teams') {
                            Get-Process -Name $pn -ErrorAction SilentlyContinue | ForEach-Object { Write-Log "  Đóng $($_.Name)"; Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue }
                        }
                        Remove-OfficeKeys
                        foreach ($o in @(Get-Ospp)) {
                            Write-Log '  Xóa máy chủ KMS đã cấu hình cho Office (/remhst)'
                            [void](Invoke-Script $o '/remhst')
                        }
                        $paths = @(
                            (Join-Path $env:LOCALAPPDATA 'Microsoft\Office\Licenses'),
                            (Join-Path $env:LOCALAPPDATA 'Microsoft\Office\16.0\Licensing'),
                            (Join-Path $env:ProgramData 'Microsoft\Office\Licenses')
                        )
                        foreach ($p in $paths) { if (Test-Path $p) { Remove-Item $p -Recurse -Force -ErrorAction SilentlyContinue; Write-Log "  Xóa giấy phép lưu tạm: $p" } }
                        foreach ($k in 'HKCU:\Software\Microsoft\Office\16.0\Common\Licensing', 'HKCU:\Software\Microsoft\Office\16.0\Common\Identity', 'HKCU:\Software\Microsoft\Office\15.0\Common\Licensing', 'HKCU:\Software\Microsoft\Office\15.0\Common\Identity') {
                            if (Test-Path $k) { Remove-Item $k -Recurse -Force -ErrorAction SilentlyContinue; Write-Log "  Xóa Registry: $k" }
                        }
                        Write-Log 'HOÀN TẤT. Đã đăng xuất tài khoản Office và xóa toàn bộ giấy phép. Khởi động lại máy rồi mở Word để đăng nhập/nhập key mới.'
                    }
                    'OfficeInstall' {
                        $ospps = @(Get-Ospp)
                        if ($ospps.Count -eq 0) { Write-Log 'Không tìm thấy OSPP.VBS - hãy mở Word > File > Account để nhập key.'; return }
                        foreach ($o in $ospps) {
                            Write-Log 'Cài key Office mới...'
                            [void](Invoke-Script $o "/inpkey:$($job.Key)")
                            Write-Log 'Kích hoạt Office (cần Internet)...'
                            [void](Invoke-Script $o '/act')
                        }
                        Write-Log 'Xong - xem kết quả kích hoạt ở các dòng phía trên.'
                    }
                    'WinStatus' {
                        Write-Log 'Thông tin bản quyền Windows:'
                        [void](Invoke-Script $slmgr '/dli')
                        [void](Invoke-Script $slmgr '/xpr')
                    }
                    'WinRemove1' {
                        Write-Log 'XÓA KEY WINDOWS - Cách 1 (gỡ key và xóa khỏi Registry):'
                        Write-Log '  slmgr /upk - gỡ key đang cài'
                        [void](Invoke-Script $slmgr '/upk')
                        Write-Log '  slmgr /cpky - xóa key khỏi Registry'
                        [void](Invoke-Script $slmgr '/cpky')
                        if ($job.Rearm) {
                            Write-Log '  slmgr /rearm - đặt lại trạng thái kích hoạt'
                            [void](Invoke-Script $slmgr '/rearm')
                        }
                        Write-Log 'HOÀN TẤT. Khởi động lại máy, sau đó nhập key mới bằng nút "Nhập key Windows mới".'
                    }
                    'WinRemove2' {
                        Write-Log 'XÓA KEY WINDOWS - Cách 2 (gỡ sạch kích hoạt KMS - máy từng dùng công cụ kích hoạt lậu):'
                        [void](Invoke-Script $slmgr '/upk')
                        [void](Invoke-Script $slmgr '/cpky')
                        Write-Log '  slmgr /ckms - xóa máy chủ KMS đã cấu hình'
                        [void](Invoke-Script $slmgr '/ckms')
                        [void](Invoke-Script $slmgr '/ckhc')
                        Write-Log '  Tìm tác vụ hẹn giờ của công cụ kích hoạt lậu (KMSAuto, AutoKMS, KMSpico, AutoPico)...'
                        Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -match '(?i)kms|autopico|kmspico' -or $_.TaskPath -match '(?i)kms' } | ForEach-Object {
                            Write-Log "    Xóa tác vụ: $($_.TaskPath)$($_.TaskName)"
                            Unregister-ScheduledTask -TaskName $_.TaskName -TaskPath $_.TaskPath -Confirm:$false -ErrorAction SilentlyContinue
                        }
                        Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '(?i)^(kmseldi|service_kms|kmspico|autokms)' -or $_.PathName -match '(?i)kmsauto|kmspico|autopico|autokms' } | ForEach-Object {
                            Write-Log "    Xóa dịch vụ: $($_.DisplayName)"
                            Stop-Service -Name $_.Name -Force -ErrorAction SilentlyContinue; & sc.exe delete $_.Name | Out-Null
                        }
                        foreach ($d in @((Join-Path $env:windir 'KMSAutoS'), (Join-Path $env:windir 'AAct_Tools'), (Join-Path $env:ProgramData 'KMSAutoS'), (Join-Path $env:ProgramData 'KMSAuto'), (Join-Path $env:ProgramFiles 'KMSpico'), (Join-Path $env:ProgramFiles 'KMSAuto Net'))) {
                            if (Test-Path $d) { Remove-Item $d -Recurse -Force -ErrorAction SilentlyContinue; Write-Log "    Xóa thư mục: $d" }
                        }
                        Write-Log 'HOÀN TẤT. Nên quét virus toàn máy (công cụ kích hoạt lậu thường kèm mã độc), khởi động lại rồi nhập key bản quyền.'
                    }
                    'WinInstall' {
                        Write-Log 'Cài key Windows mới...'
                        [void](Invoke-Script $slmgr "/ipk $($job.Key)")
                        Write-Log 'Kích hoạt Windows (cần Internet)...'
                        [void](Invoke-Script $slmgr '/ato')
                        Write-Log 'Xong - xem kết quả kích hoạt ở các dòng phía trên.'
                    }
                }
            }

            'MachineInfo' {
                $sync.Progress = -1
                Write-Log 'Đang thu thập thông tin máy tính...'
                $sync.InfoText = & ([scriptblock]::Create($job.Script))
                $sync.InfoTitle = 'Thông tin máy tính'
                $sync.InfoFile = 'ThongTinMay_{0}.txt' -f $env:COMPUTERNAME
                $sync.ShowInfo = $true
            }

            'IpInfo' {
                $sync.Progress = -1
                $L = New-Object System.Collections.ArrayList
                [void]$L.Add("ĐỊA CHỈ IP CỦA MÁY - $(Get-Date -Format 'dd/MM/yyyy HH:mm')")
                [void]$L.Add('')
                Write-Log 'Đang lấy địa chỉ IP Public (Internet)...'
                $pub4 = $null; $pub6 = $null
                try { $wc = New-Object Net.WebClient; $pub4 = $wc.DownloadString('https://api.ipify.org').Trim() } catch { }
                try { $wc = New-Object Net.WebClient; $pub6 = $wc.DownloadString('https://api64.ipify.org').Trim(); if ($pub6 -eq $pub4) { $pub6 = $null } } catch { }
                [void]$L.Add('■ IP Public (địa chỉ ra Internet)')
                [void]$L.Add('-' * 60)
                [void]$L.Add(('IPv4           : {0}' -f $(if ($pub4) { $pub4 } else { '(không lấy được - kiểm tra kết nối Internet)' })))
                if ($pub6) { [void]$L.Add(('IPv6           : {0}' -f $pub6)) }
                foreach ($n in @(Get-NetIPConfiguration -Detailed -ErrorAction SilentlyContinue | Where-Object { $_.NetAdapter.Status -eq 'Up' })) {
                    [void]$L.Add('')
                    [void]$L.Add("■ $($n.InterfaceAlias)  ($($n.NetAdapter.InterfaceDescription))")
                    [void]$L.Add('-' * 60)
                    $ip4 = @($n.IPv4Address | ForEach-Object { "$($_.IPAddress)/$($_.PrefixLength)" }) -join ', '
                    $ip6 = @($n.AllIPAddresses | Where-Object { $_.AddressFamily -eq 'IPv6' -and $_.IPAddress -notlike 'fe80*' } | ForEach-Object IPAddress) -join ', '
                    $dhcp = if ($n.NetIPv4Interface.Dhcp -eq 'Enabled') { 'Tự động (DHCP)' } else { 'IP tĩnh' }
                    [void]$L.Add(('IPv4 nội bộ    : {0}' -f $ip4))
                    if ($ip6) { [void]$L.Add(('IPv6           : {0}' -f $ip6)) }
                    [void]$L.Add(('Gateway        : {0}' -f (@($n.IPv4DefaultGateway | ForEach-Object NextHop) -join ', ')))
                    [void]$L.Add(('DNS            : {0}' -f (@($n.DNSServer | Where-Object { $_.AddressFamily -eq 2 } | ForEach-Object { $_.ServerAddresses }) -join ', ')))
                    [void]$L.Add(('Kiểu cấp IP    : {0}' -f $dhcp))
                    [void]$L.Add(('Địa chỉ MAC    : {0}' -f $n.NetAdapter.MacAddress))
                    [void]$L.Add(('Tốc độ         : {0}' -f $n.NetAdapter.LinkSpeed))
                }
                $sync.InfoText = $L -join "`r`n"
                $sync.InfoTitle = 'Địa chỉ IP của máy'
                $sync.InfoFile = 'DiaChiIP_{0}.txt' -f $env:COMPUTERNAME
                $sync.ShowInfo = $true
                Write-Log ('IP nội bộ / Public: {0} / {1}' -f ((@(Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object { $_.IPv4DefaultGateway } | ForEach-Object { $_.IPv4Address.IPAddress }) -join ', ')), $pub4)
            }

            'NetTest' {
                $sync.Progress = -1
                Write-Log 'KIỂM TRA KẾT NỐI INTERNET:'
                $gw = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object { $_.IPv4DefaultGateway } | ForEach-Object { $_.IPv4DefaultGateway.NextHop }) | Select-Object -First 1
                $tests = @()
                if ($gw) { $tests += @{ Name = "Modem/Router ($gw)"; Host = $gw } } else { Write-Log '  [X] Không có Gateway - máy chưa kết nối mạng (kiểm tra dây mạng/Wi-Fi).' }
                $tests += @{ Name = 'Internet (8.8.8.8)'; Host = '8.8.8.8' }
                foreach ($tt in $tests) {
                    $r = Test-Connection -ComputerName $tt.Host -Count 3 -ErrorAction SilentlyContinue
                    if ($r) { Write-Log ('  [OK] {0,-30} phản hồi {1:N0} ms' -f $tt.Name, (($r | Measure-Object -Property ResponseTime -Average).Average)) }
                    else { Write-Log ('  [X]  {0,-30} KHÔNG phản hồi' -f $tt.Name) }
                }
                try { $d = Resolve-DnsName -Name 'www.google.com' -Type A -ErrorAction Stop | Select-Object -First 1; Write-Log ('  [OK] {0,-30} {1}' -f 'Phân giải tên miền (DNS)', $d.IPAddress) }
                catch { Write-Log ('  [X]  {0,-30} LỖI - thử "Đổi DNS" hoặc "Xóa bộ nhớ đệm DNS"' -f 'Phân giải tên miền (DNS)') }
                try {
                    $sw = [Diagnostics.Stopwatch]::StartNew()
                    $req = [Net.HttpWebRequest]::Create('http://www.msftconnecttest.com/connecttest.txt'); $req.Timeout = 10000
                    $resp = $req.GetResponse(); $resp.Close()
                    Write-Log ('  [OK] {0,-30} {1} ms' -f 'Truy cập web', $sw.ElapsedMilliseconds)
                } catch { Write-Log ('  [X]  {0,-30} LỖI - {1}' -f 'Truy cập web', $_.Exception.Message) }
                Write-Log 'Kiểm tra xong.'
            }

            'SetDns' {
                $sync.Progress = -1
                $ads = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })
                if ($ads.Count -eq 0) { Write-Log 'Không có card mạng nào đang kết nối.'; return }
                foreach ($a in $ads) {
                    if ($job.Servers) {
                        Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ServerAddresses $job.Servers -ErrorAction Stop
                        Write-Log "  $($a.Name): DNS = $($job.Servers -join ', ')"
                    } else {
                        Set-DnsClientServerAddress -InterfaceIndex $a.ifIndex -ResetServerAddresses -ErrorAction Stop
                        Write-Log "  $($a.Name): DNS = Tự động (theo modem/nhà mạng)"
                    }
                }
                & ipconfig.exe /flushdns | Out-Null
                Write-Log "HOÀN TẤT: Đã đổi DNS sang $($job.Label) và xóa bộ nhớ đệm DNS."
            }

            'FlushDns' {
                & ipconfig.exe /flushdns | Out-Null
                Write-Log 'HOÀN TẤT: Đã xóa bộ nhớ đệm DNS.'
            }

            'WifiPass' {
                $sync.Progress = -1
                $tmp = Join-Path $DL ('wifi_' + [Guid]::NewGuid().ToString('N'))
                New-Item -ItemType Directory -Force -Path $tmp | Out-Null
                & netsh.exe wlan export profile key=clear folder="$tmp" | Out-Null
                $L = New-Object System.Collections.ArrayList
                [void]$L.Add("MẬT KHẨU WI-FI ĐÃ LƯU TRÊN MÁY - $(Get-Date -Format 'dd/MM/yyyy HH:mm')")
                [void]$L.Add('-' * 60)
                $files = @(Get-ChildItem -Path $tmp -Filter *.xml -ErrorAction SilentlyContinue)
                foreach ($fx in $files) {
                    try {
                        [xml]$x = Get-Content -LiteralPath $fx.FullName -Raw
                        $name = $x.WLANProfile.SSIDConfig.SSID.name
                        if (-not $name) { $name = $x.WLANProfile.name }
                        $key = $x.WLANProfile.MSM.security.sharedKey.keyMaterial
                        if (-not $key) { $key = '(mạng không có mật khẩu hoặc dùng tài khoản doanh nghiệp)' }
                        [void]$L.Add(('{0,-32} : {1}' -f $name, $key))
                    } catch { }
                }
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
                if ($files.Count -eq 0) { [void]$L.Add('Không có mạng Wi-Fi nào được lưu (hoặc máy không có card Wi-Fi).') }
                $sync.InfoText = $L -join "`r`n"
                $sync.InfoTitle = 'Mật khẩu Wi-Fi đã lưu'
                $sync.InfoFile = 'MatKhauWifi_{0}.txt' -f $env:COMPUTERNAME
                $sync.ShowInfo = $true
                Write-Log "Đã đọc $($files.Count) mạng Wi-Fi đã lưu."
            }

            'Cleanup' {
                $sync.Progress = -1
                $drive = Get-PSDrive -Name ($env:SystemDrive.TrimEnd(':'))
                $freeBefore = $drive.Free
                function Get-FolderSize($p) { (Get-ChildItem -LiteralPath $p -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum }
                $targets = @(
                    @{ Name = 'File tạm của người dùng (%TEMP%)'; Path = $env:TEMP },
                    @{ Name = 'File tạm của Windows';              Path = (Join-Path $env:windir 'Temp') },
                    @{ Name = 'Bộ nhớ đệm Windows Update';         Path = (Join-Path $env:windir 'SoftwareDistribution\Download'); Svc = 'wuauserv' },
                    @{ Name = 'Báo cáo lỗi Windows';               Path = (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportArchive') },
                    @{ Name = 'Báo cáo lỗi Windows (hàng đợi)';    Path = (Join-Path $env:ProgramData 'Microsoft\Windows\WER\ReportQueue') }
                )
                Write-Log 'DỌN DẸP NHANH:'
                foreach ($tg in $targets) {
                    if (-not (Test-Path -LiteralPath $tg.Path)) { continue }
                    $before = [double](Get-FolderSize $tg.Path)
                    if ($tg.Svc) { Stop-Service -Name $tg.Svc -Force -ErrorAction SilentlyContinue }
                    Get-ChildItem -LiteralPath $tg.Path -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                    if ($tg.Svc) { Start-Service -Name $tg.Svc -ErrorAction SilentlyContinue }
                    $after = [double](Get-FolderSize $tg.Path)
                    Write-Log ('  {0,-34} giải phóng {1,8:N1} MB' -f $tg.Name, (($before - $after) / 1MB))
                }
                try { Delete-DeliveryOptimizationCache -Force -ErrorAction Stop; Write-Log '  Bộ nhớ đệm Delivery Optimization     đã xóa' } catch { }
                try { Clear-RecycleBin -Force -ErrorAction Stop; Write-Log '  Thùng rác                            đã làm trống' } catch { Write-Log '  Thùng rác                            đã trống' }
                Start-Sleep -Seconds 1
                $drive = Get-PSDrive -Name ($env:SystemDrive.TrimEnd(':'))
                $freed = [Math]::Max(0, $drive.Free - $freeBefore)
                Write-Log ('HOÀN TẤT: Đã giải phóng khoảng {0:N0} MB trên ổ {1}. Dung lượng trống hiện tại: {2:N1} GB.' -f ($freed / 1MB), $env:SystemDrive, ($drive.Free / 1GB))
                Write-Log '(Một số file đang được ứng dụng khác sử dụng sẽ được bỏ qua - điều này là bình thường.)'
            }

            'OfficeRemoveAll' {
                $odt = Join-Path $DL 'Office_Remove'
                New-Item -ItemType Directory -Force -Path $odt | Out-Null
                if (-not (New-RestorePoint 'Trước khi gỡ sạch Office')) { Write-Log 'Đã hủy.'; return }
                $setup = Get-Download 'https://officecdn.microsoft.com/pr/wsus/setup.exe'
                if (-not (Test-Signature $setup '^Microsoft Corporation$')) { return }
                Move-Item -Path $setup -Destination (Join-Path $odt 'setup.exe') -Force
                $xml = @"
<Configuration>
  <Remove All="TRUE" />
  <Display Level="Full" AcceptEULA="TRUE" />
  <Property Name="FORCEAPPSHUTDOWN" Value="TRUE" />
</Configuration>
"@
                Set-Content -Path (Join-Path $odt 'remove.xml') -Value $xml -Encoding UTF8
                $sync.Progress = -1
                Write-Log 'Đang gỡ toàn bộ Office (Click-to-Run) bằng Office Deployment Tool của Microsoft...'
                $code = Start-AndWait (Join-Path $odt 'setup.exe') '/configure remove.xml' $odt
                if ($code -eq 0) { Write-Log 'HOÀN TẤT: Đã gỡ Office. Hãy khởi động lại máy trước khi cài bản Office khác.' }
                else { Write-Log "Office Deployment Tool kết thúc với mã $code. Nếu Office vẫn còn, hãy dùng 'Gỡ sạch Office - Cách 2'." }
            }

            'LicenseBackup' {
                $sync.Progress = -1
                $file = Join-Path ([Environment]::GetFolderPath('Desktop')) ('BanQuyen_{0}_{1:yyyyMMdd_HHmmss}.txt' -f $env:COMPUTERNAME, (Get-Date))
                $sb = New-Object Text.StringBuilder
                [void]$sb.AppendLine("THÔNG TIN BẢN QUYỀN - Máy: $env:COMPUTERNAME - $(Get-Date -Format 'dd/MM/yyyy HH:mm:ss')")
                [void]$sb.AppendLine('=' * 70)
                [void]$sb.AppendLine("Key Windows gốc (BIOS/OEM): $($job.OemKey)")
                [void]$sb.AppendLine("Key Windows đang cài      : $($job.InstalledKey)")
                [void]$sb.AppendLine('')
                [void]$sb.AppendLine('--- Windows (slmgr /dlv) ---')
                $slmgr = Join-Path $env:windir 'System32\slmgr.vbs'
                (& cscript.exe //nologo $slmgr /dlv 2>&1) | ForEach-Object { [void]$sb.AppendLine("$_") }
                foreach ($b in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
                    foreach ($v in 'Office16', 'Office15', 'Office14') {
                        $o = Join-Path $b "Microsoft Office\$v\OSPP.VBS"
                        if (Test-Path $o) {
                            [void]$sb.AppendLine(''); [void]$sb.AppendLine("--- Office ($o /dstatus) ---")
                            (& cscript.exe //nologo $o /dstatus 2>&1) | ForEach-Object { [void]$sb.AppendLine("$_") }
                        }
                    }
                }
                [IO.File]::WriteAllText($file, $sb.ToString(), (New-Object Text.UTF8Encoding($true)))
                Write-Log "HOÀN TẤT: Đã lưu thông tin bản quyền ra Desktop: $file"
                Write-Log 'Lưu ý: file chứa key bản quyền - hãy cất giữ cẩn thận, không chia sẻ công khai.'
            }

            'SelfUpdate' {
                # Tu cap nhat ban .exe: tai ban moi -> kiem tra SHA-256 + phien ban -> thay file exe -> mo lai
                $target = $job.Target
                Write-Log "TỰ CẬP NHẬT lên phiên bản $($job.Version):"
                $fail = {
                    param($why)
                    Write-Log "  ✗ $why"
                    Write-Log '  Không cập nhật tự động được - mở trang tải để bạn tải thủ công.'
                    if ($job.Page -match '^https?://') { Open-Url $job.Page }
                }
                try { $file = Get-Download $job.Url } catch { & $fail "Không tải được bản mới: $($_.Exception.Message)"; return }
                $sync.Progress = -1
                $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
                if ($hash -ne ([string]$job.Sha256).Trim().ToUpperInvariant()) {
                    Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
                    & $fail 'Mã kiểm tra SHA-256 KHÔNG KHỚP - file tải về bị lỗi hoặc đã bị sửa đổi, đã hủy.'
                    return
                }
                Write-Log '  ✓ Mã kiểm tra SHA-256 khớp - file nguyên vẹn.'
                $fv = (Get-Item -LiteralPath $file).VersionInfo.FileVersion
                $norm = { param($v) $p = @(([string]$v).Split('.') | Where-Object { $_ -ne '' }); while ($p.Count -lt 4) { $p += '0' }; [version]($p[0..3] -join '.') }
                if (-not $fv -or ((& $norm $fv) -lt (& $norm $job.Version))) {
                    & $fail "File tải về có phiên bản '$fv', không phải $($job.Version) - đã hủy."
                    return
                }
                $old = "$target.old"
                try {
                    Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue
                    Move-Item -LiteralPath $target -Destination $old -Force -ErrorAction Stop
                    try { Copy-Item -LiteralPath $file -Destination $target -Force -ErrorAction Stop }
                    catch { Move-Item -LiteralPath $old -Destination $target -Force -ErrorAction SilentlyContinue; throw }
                    Unblock-File -LiteralPath $target -ErrorAction SilentlyContinue
                } catch { & $fail "Không thay được file exe: $($_.Exception.Message)"; return }
                Write-Log "  ✓ Đã cập nhật: $target"
                Write-Log '  Đang khởi động lại công cụ...'
                $sync.RestartExe = $target
            }

            'UpdateCheck' {
                $sync.Progress = -1
                if (-not $job.Silent) { Write-Log 'Đang kiểm tra phiên bản mới...' }
                try {
                    $wc = New-Object Net.WebClient
                    $wc.Encoding = [Text.Encoding]::UTF8
                    $wc.Headers['User-Agent'] = $UA
                    $u = $job.Url
                    if ($u -match '^https?://') { $u += $(if ($u.Contains('?')) { '&' } else { '?' }) + 't=' + [DateTime]::UtcNow.Ticks }  # tranh bo nho dem
                    $info = $wc.DownloadString($u) | ConvertFrom-Json
                    $new = [version]$info.version
                } catch {
                    if (-not $job.Silent) { Write-Log 'Không kiểm tra được cập nhật: mất kết nối Internet hoặc máy chủ chưa có thông tin phiên bản. Vui lòng thử lại sau.' }
                    return
                }
                if ($new -gt [version]$job.Current) {
                    Write-Log "Đã có phiên bản mới: $new (bạn đang dùng $($job.Current))."
                    $sync.UpdateInfo = $info
                    $sync.UpdateSilent = [bool]$job.Silent
                    $sync.ShowUpdate = $true
                } elseif (-not $job.Silent) {
                    Write-Log "Bạn đang dùng phiên bản mới nhất ($($job.Current))."
                }
            }

            'TimeSync' {
                $sync.Progress = -1
                if ($job.SetVN) {
                    & tzutil.exe /s 'SE Asia Standard Time'
                    Write-Log 'Đã đặt múi giờ (UTC+07:00) Bangkok, Hà Nội, Jakarta.'
                }
                Set-Service -Name w32time -StartupType Automatic -ErrorAction SilentlyContinue
                Start-Service -Name w32time -ErrorAction SilentlyContinue
                & w32tm.exe /config '/manualpeerlist:time.windows.com,0x9 time.google.com,0x9 pool.ntp.org,0x9' /syncfromflags:manual /reliable:no /update | Out-Null
                Restart-Service -Name w32time -Force -ErrorAction SilentlyContinue
                Start-Sleep -Seconds 2
                $out = (& w32tm.exe /resync /force) -join ' '
                if ($LASTEXITCODE -eq 0) {
                    Write-Log 'Đã đồng bộ giờ với máy chủ thời gian Internet.'
                } else {
                    Write-Log "Đồng bộ NTP thất bại ($out). Thử lấy giờ qua HTTPS..."
                    try {
                        $r = [Net.HttpWebRequest]::Create('https://www.google.com')
                        $r.Method = 'HEAD'; $r.UserAgent = $UA
                        $resp = $r.GetResponse(); $d = $resp.Headers['Date']; $resp.Close()
                        $t = [DateTime]::Parse($d, [Globalization.CultureInfo]::InvariantCulture).ToLocalTime()
                        Set-Date -Date $t | Out-Null
                        Write-Log 'Đã đặt giờ theo máy chủ Google.'
                    } catch { Write-Log "Không lấy được giờ chuẩn: $($_.Exception.Message)" }
                }
                Write-Log ('Giờ hiện tại của máy: {0:dd/MM/yyyy HH:mm:ss}' -f (Get-Date))
            }

            'HostsReset' {
                $hosts = Join-Path $env:windir 'System32\drivers\etc\hosts'
                if (Test-Path $hosts) {
                    $bak = "$hosts.bak_{0:yyyyMMdd_HHmmss}" -f (Get-Date)
                    Copy-Item -Path $hosts -Destination $bak -Force
                    Write-Log "Đã sao lưu file hosts cũ: $bak"
                    $item = Get-Item $hosts -Force
                    $item.Attributes = 'Normal'
                }
                $default = @'
# Copyright (c) 1993-2009 Microsoft Corp.
#
# This is a sample HOSTS file used by Microsoft TCP/IP for Windows.
#
# This file contains the mappings of IP addresses to host names. Each
# entry should be kept on an individual line. The IP address should
# be placed in the first column followed by the corresponding host name.
# The IP address and the host name should be separated by at least one
# space.
#
# Additionally, comments (such as these) may be inserted on individual
# lines or following the machine name denoted by a '#' symbol.
#
# For example:
#
#      102.54.94.97     rhino.acme.com          # source server
#       38.25.63.10     x.acme.com              # x client host

# localhost name resolution is handled within DNS itself.
#	127.0.0.1       localhost
#	::1             localhost
'@
                [IO.File]::WriteAllText($hosts, ($default -replace "`r?`n", "`r`n") + "`r`n", [Text.Encoding]::ASCII)
                & ipconfig.exe /flushdns | Out-Null
                Write-Log 'HOÀN TẤT: File hosts đã về mặc định và đã xóa bộ nhớ đệm DNS.'
            }
        }
    }

    while (-not $sync.Stop) {
        $job = $null
        if ($sync.Jobs.TryDequeue([ref]$job)) {
            $sync.Busy = $true; $sync.Current = $job.Name; $sync.Progress = 0
            try { Start-ToolJob $job }
            catch { Write-Log "LỖI ($($job.Name)): $($_.Exception.Message)" }
            # Cai/go phan mem xong -> giao dien cap nhat lai dau "da cai"
            if ($job.Kind -in 'Exe', 'Portable', 'Office', 'Store', 'OfficeRemoveAll', 'AutodeskClean') { $sync.RefreshInstalled = $true }
            $sync.Busy = $false; $sync.Current = ''; $sync.Progress = 0
        } else {
            Start-Sleep -Milliseconds 250
        }
    }
}

$runspace = [RunspaceFactory]::CreateRunspace()
$runspace.ApartmentState = 'STA'
$runspace.Open()
$ps = [PowerShell]::Create()
$ps.Runspace = $runspace
[void]$ps.AddScript($worker).AddArgument($sync)
[void]$ps.BeginInvoke()

# ------------------------------------------------------------------
# Danh sach chuc nang
# ------------------------------------------------------------------
#   Signer : nha phat hanh trong chu ky so cua file cai (bieu thuc chinh quy)
#   Winget : ma goi winget dung khi link cua hang loi
#   Detect : nhan biet "da cai" theo ten trong danh sach Programs and Features (DetectPath / DetectAppx cho truong hop dac biet)
$installApps = @(
    @{ Name='UniKey';  Kind='Portable'; Url='https://www.unikey.org/assets/release/unikey46RC2-230919-win64.zip'; Folder='UniKey'; Exe='UniKeyNT.exe'; Winget='UniKey.UniKey'; Detect='^UniKey'; DetectPath='UniKey\UniKeyNT.exe' }
    @{ Name='EVKey';   Kind='Portable'; Url='https://github.com/lamquangminh/EVKey/releases/download/Release/EVKey.zip'; Folder='EVKey'; Exe='EVKey64.exe'; Winget='lamquangminh.EVKey'; Detect='^EVKey'; DetectPath='EVKey\EVKey64.exe' }
    @{ Name='Office 2019'; Kind='Office'; Product='ProPlus2019Retail'; Channel='Current'; Confirm=$true; Detect='^Microsoft Office .*2019' }
    @{ Name='Office 2021'; Kind='Office'; Product='ProPlus2021Retail'; Channel='Current'; Confirm=$true; Detect='^Microsoft Office .*2021' }
    @{ Name='Office 365';  Kind='Office'; Product='O365ProPlusRetail'; Channel='Current'; Confirm=$true; Detect='^Microsoft 365' }
    @{ Name='WinRAR';  Kind='Exe'; Page='https://www.rarlab.com/download.htm'; Pattern='href="(/rar/winrar-x64-\d+\.exe)"'; Base='https://www.rarlab.com'; Url='https://www.rarlab.com/rar/winrar-x64-723.exe'; Args='/S'; Signer='^win\.rar GmbH$'; Winget='RARLab.WinRAR'; Detect='^WinRAR' }
    @{ Name='WinZip';  Kind='Exe'; Url='https://download.winzip.com/gl/nkln/winzip76-home.exe'; Args=$null; Signer='COREL|WinZip|Alludo'; Winget='Corel.WinZip'; Detect='^WinZip' }
    @{ Name='UltraViewer'; Kind='Exe'; Page='https://www.ultraviewer.net/vi/download.html'; Pattern='href="(https://[^"]+UltraViewer_setup[^"]+\.exe)"'; Base=''; Url='https://dl2.ultraviewer.net/UltraViewer_setup_6.6.133_vi.exe'; Args='/VERYSILENT /NORESTART /SP-'; Signer='DUC FABULOUS'; Winget='DucFabulous.UltraViewer'; Detect='^UltraViewer' }
    @{ Name='AnyDesk'; Kind='Exe'; Url='https://download.anydesk.com/AnyDesk.exe'; Args='--install "C:\Program Files (x86)\AnyDesk" --start-with-win --create-shortcuts --create-desktop-icon --silent'; Signer='^AnyDesk Software GmbH$'; Winget='AnyDesk.AnyDesk'; Detect='^AnyDesk' }
    @{ Name='Google Chrome'; Kind='Exe'; Url='https://dl.google.com/chrome/install/latest/chrome_installer.exe'; Args='/silent /install'; Signer='^Google LLC$'; Winget='Google.Chrome'; Detect='^Google Chrome$' }
    @{ Name='Firefox'; Kind='Exe'; Url='https://download.mozilla.org/?product=firefox-latest-ssl&os=win64&lang=vi'; Args='-ms'; Signer='^Mozilla Corporation$'; Winget='Mozilla.Firefox'; Detect='^Mozilla Firefox' }
    @{ Name='Foxit Reader (đọc file PDF)'; Kind='Exe'; Url='https://www.foxit.com/downloads/latest.html?product=Foxit-Reader&platform=Windows&version=&package_type=exe&language=English'; Args=$null; OpenOnFail='https://www.foxit.com/pdf-reader/'; Signer='Foxit'; Winget='Foxit.FoxitReader'; Detect='^Foxit (PDF )?Reader' }
    @{ Name='Notepad++'; Kind='Exe'; Page='https://api.github.com/repos/notepad-plus-plus/notepad-plus-plus/releases/latest'; Pattern='"browser_download_url":\s*"([^"]+Installer\.x64\.exe)"'; Base=''; Url='https://github.com/notepad-plus-plus/notepad-plus-plus/releases/download/v8.9.9.1/npp.8.9.9.1.Installer.x64.exe'; Args='/S'; Signer='NOTEPAD\+\+'; Winget='Notepad++.Notepad++'; Detect='^Notepad\+\+' }
    @{ Name='TeamViewer'; Kind='Exe'; Url='https://download.teamviewer.com/download/TeamViewer_Setup_x64.exe'; Args='/S'; OpenOnFail='https://www.teamviewer.com/vi/download/windows/'; Signer='^TeamViewer'; Winget='TeamViewer.TeamViewer'; Detect='^TeamViewer' }
    @{ Name='Zoom'; Kind='Exe'; Url='https://zoom.us/client/latest/ZoomInstallerFull.exe?archType=x64'; Args=$null; OpenOnFail='https://zoom.us/download'; Signer='^Zoom'; Winget='Zoom.Zoom'; Detect='^Zoom' }
    @{ Name='Gemini'; Kind='Exe'; Url='https://gemini.google/download/windows/'; Args=$null; OpenOnFail='https://gemini.google/desktop/'; Signer='^Google LLC$'; Detect='^Gemini$' }
    @{ Name='Cốc Cốc'; Kind='Exe'; Url='https://files.coccoc.com/browser/x64/coccoc_standalone_vi.exe'; Args=$null; OpenOnFail='https://coccoc.com/download'; Signer='(?i)coc ?coc'; Winget='CocCoc.CocCoc'; Detect='^C[oố]c C[oố]c' }
    @{ Name='ChatGPT'; Kind='Store'; StoreId='9NT1R1C2HH7J'; DetectAppx='*ChatGPT*' }
    @{ Name='Claude';  Kind='Exe'; Url='https://claude.ai/api/desktop/win32/x64/setup/latest/redirect'; Args=$null; OpenOnFail='https://claude.ai/download'; Signer='Anthropic'; Winget='Anthropic.Claude'; Detect='^Claude$'; DetectAppx='*Claude*' }
    @{ Name='Zalo';    Kind='Exe'; Url='https://zalo.me/download/zalo-pc'; Args=$null; Signer='^VNG'; Winget='VNGCorp.Zalo'; Detect='^Zalo' }
    @{ Name='Telegram'; Kind='Exe'; Url='https://telegram.org/dl/desktop/win64'; Args='/VERYSILENT /NORESTART /SP-'; Signer='^Telegram FZ-LLC$'; Winget='Telegram.TelegramDesktop'; Detect='^Telegram Desktop' }
)

$uninstallTools = @(
    @{ Text='Gỡ cài đặt phần mềm';        File='appwiz.cpl' }
    @{ Text='Ứng dụng đã cài (Settings)';  File='ms-settings:appsfeatures' }
    @{ Text='Bật/tắt tính năng Windows';   File='optionalfeatures.exe' }
    @{ Text='Ứng dụng khởi động'; File='ms-settings:startupapps' }
)

$fixTools = @(
    @{ Text='Quét & sửa file hệ thống (SFC)'; File='cmd.exe'; Args='/k title SFC & sfc /scannow'; Confirm='Quá trình quét có thể mất 10-30 phút. Tiếp tục?' }
    @{ Text='Sửa ảnh Windows (DISM)';        File='cmd.exe'; Args='/k title DISM & DISM /Online /Cleanup-Image /RestoreHealth'; Confirm='DISM cần Internet và có thể mất 10-30 phút. Tiếp tục?' }
    @{ Text='Kiểm tra ổ đĩa C: (CHKDSK)';     File='cmd.exe'; Args='/k title CHKDSK & echo Y| chkdsk C: /f /r & echo. & echo Khoi dong lai may de bat dau kiem tra o dia.'; Confirm='CHKDSK sẽ được lên lịch chạy ở lần khởi động lại tiếp theo. Tiếp tục?' }
    @{ Text='Sửa lỗi Windows Update';         File='cmd.exe'; Args='/k title Reset Windows Update & net stop wuauserv & net stop bits & net stop cryptsvc & ren %windir%\SoftwareDistribution SoftwareDistribution.old_%random% & ren %windir%\System32\catroot2 catroot2.old_%random% & net start cryptsvc & net start bits & net start wuauserv & echo. & echo Da xong.'; Confirm='Dừng dịch vụ Windows Update và làm mới bộ nhớ đệm cập nhật (sẽ tạo điểm khôi phục trước). Tiếp tục?'; RestorePoint=$true }
    @{ Text='Tạo điểm khôi phục';             Job=@{ Name='Tạo điểm khôi phục'; Kind='RestorePoint' } }
    @{ Text='Trình khắc phục sự cố';          File='ms-settings:troubleshoot' }
    @{ Text='Dọn dẹp ổ đĩa';                  File='cleanmgr.exe' }
    @{ Text='Chẩn đoán bộ nhớ RAM';           File='mdsched.exe' }
    @{ Text='Khôi phục hệ thống';             File='rstrui.exe' }
    @{ Text='Trình quản lý thiết bị';         File='devmgmt.msc' }
    @{ Text='Dịch vụ (Services)';             File='services.msc' }
    @{ Text='Cấu hình khởi động';  File='msconfig.exe' }
    @{ Text='Trình xem sự kiện';              File='eventvwr.msc' }
    @{ Text='Task Manager';                   File='taskmgr.exe' }
)

# ------------------------------------------------------------------
# Hanh dong
# ------------------------------------------------------------------
function Add-Job($job) {
    if ($job.Confirm -eq $true) {
        $r = [Windows.Forms.MessageBox]::Show("Cài $($job.Name) (64-bit) trực tiếp từ máy chủ Microsoft.`n`n- Dung lượng tải khoảng 3-4 GB`n- Cần bản quyền (key hoặc tài khoản Microsoft) để kích hoạt`n- Nên gỡ các bản Office cũ trước khi cài`n`nTiếp tục?", 'Xác nhận', 'YesNo', 'Question')
        if ($r -ne 'Yes') { return }
    }
    $sync.Jobs.Enqueue($job)
    if ($sync.Busy) { $sync.Log.Enqueue(('[{0:HH:mm:ss}] Đã thêm "{1}" vào hàng đợi.' -f (Get-Date), $job.Name)) }
}

$adskTips = @'
Nếu sau khi chạy "Gỡ sạch Autodesk" vẫn còn sót phần mềm, hoặc cài lại bản có bản quyền vẫn bị lỗi, hãy thử lần lượt các cách sau:

1. Khởi động lại máy và chạy "Gỡ sạch Autodesk" thêm 1 lần
   Nhiều file và dịch vụ đang bị Windows khóa nên chưa xóa được. Sau khi khởi động lại, chúng được giải phóng và lần chạy thứ 2 sẽ dọn nốt.

2. Tạm tắt phần mềm diệt virus
   Windows Defender, Kaspersky, ESET... có thể chặn việc sửa file hosts và xóa thư mục. Tắt tạm chế độ bảo vệ thời gian thực, chạy lại công cụ, xong thì bật lại.

3. Chạy công cụ trong Safe Mode (chế độ an toàn)
   Dùng khi file vẫn bị khóa: bấm "Cấu hình khởi động" ở tab Hệ thống > thẻ Boot > tích "Safe boot" > OK > khởi động lại. Chạy "Gỡ sạch Autodesk", rồi mở lại "Cấu hình khởi động" để bỏ tích "Safe boot".
   Lưu ý: trong Safe Mode, bước gỡ phần mềm có thể bị bỏ qua, nhưng việc xóa thư mục, dịch vụ và Registry vẫn hoạt động tốt.

4. Gỡ các mục bị kẹt bằng công cụ của Microsoft
   Bấm "Công cụ sửa lỗi gỡ cài đặt (Microsoft)" > chọn "Uninstalling" > chọn sản phẩm Autodesk còn sót trong danh sách để gỡ.

5. Khôi phục toàn bộ file hosts về mặc định
   Một số bản crack chặn máy chủ bản quyền bằng tên miền không chứa chữ "autodesk". Vào tab Hệ thống > "Khôi phục file hosts mặc định".

6. Kiểm tra tường lửa của phần mềm bảo mật khác
   Công cụ chỉ xóa được quy tắc trong tường lửa của Windows. Nếu máy có tường lửa của Kaspersky, ESET, Bitdefender..., hãy mở phần cài đặt tường lửa và xóa các quy tắc chặn Autodesk/AutoCAD.

7. Quét virus và sửa file hệ thống
   Bản crack thường đi kèm mã độc hoặc đã sửa file hệ thống. Quét toàn bộ máy (Full scan) bằng Windows Defender, sau đó chạy "Quét & sửa file hệ thống (SFC)" và "Sửa ảnh Windows (DISM)" ở tab Hệ thống.

8. Đặt lại giờ hệ thống
   Giờ máy tính sai sẽ khiến Autodesk báo lỗi bản quyền hoặc không đăng nhập được. Vào tab Hệ thống > "Đặt lại giờ hệ thống".

9. Nếu cài lại bị lỗi (ví dụ lỗi 1603, báo "đã cài đặt")
   - Xóa thư mục C:\Autodesk (thư mục giải nén bộ cài) và thư mục %TEMP%.
   - Chạy "Sửa lỗi Windows Update", cập nhật Windows đầy đủ rồi khởi động lại.
   - Tải bộ cài MỚI từ trang tài khoản Autodesk (manage.autodesk.com), không dùng lại bộ cài cũ.
   - Chuột phải vào file cài đặt > Run as administrator.

10. Nếu bản có bản quyền vẫn báo lỗi bản quyền
   - Đăng xuất rồi đăng nhập lại Autodesk ID ngay trong phần mềm.
   - Tải và cài lại "Autodesk Licensing Service" bản mới nhất từ trang hỗ trợ của Autodesk.
   - Kiểm tra mạng: tắt VPN/Proxy và thử mạng khác (mạng công ty có thể chặn máy chủ Autodesk).

11. Phương án cuối cùng
   - Liên hệ bộ phận hỗ trợ của Autodesk (nếu có gói bản quyền) và gửi kèm nhật ký trong cửa sổ này.
   - Hoặc cài lại Windows mới. Đây là cách chắc chắn nhất với máy từng cài crack trong thời gian dài.
'@

function Show-AdskTips {
    $dlg = New-Object Windows.Forms.Form
    $dlg.Text = 'Gỡ Autodesk chưa sạch - Gợi ý xử lý'
    $dlg.ClientSize = New-Object Drawing.Size(720, 600)
    $dlg.StartPosition = 'CenterParent'
    $dlg.Font = $fontUI
    $dlg.BackColor = 'White'
    $dlg.MinimizeBox = $false
    $rt = New-Object Windows.Forms.RichTextBox
    $rt.Dock = 'Fill'; $rt.ReadOnly = $true; $rt.BorderStyle = 'None'
    $rt.BackColor = 'White'
    $rt.Font = New-Object Drawing.Font('Segoe UI', 10)
    $rt.Text = $adskTips
    $bold = New-Object Drawing.Font('Segoe UI Semibold', 10.5)
    $pos = 0
    foreach ($line in $rt.Lines) {
        if ($line -match '^\d+\. ') {
            $rt.Select($pos, $line.Length); $rt.SelectionFont = $bold
            $rt.SelectionColor = [Drawing.ColorTranslator]::FromHtml('#1f2640')
        }
        $pos += $line.Length + 1
    }
    $rt.Select(0, 0)
    $pad = New-Object Windows.Forms.Panel
    $pad.Dock = 'Fill'; $pad.Padding = New-Object Windows.Forms.Padding(18, 14, 10, 6)
    $pad.Controls.Add($rt)
    $bar = New-Object Windows.Forms.Panel
    $bar.Dock = 'Bottom'; $bar.Height = 50
    $bar.Padding = New-Object Windows.Forms.Padding(0, 10, 18, 10)
    $ok = New-ToolButton 'Đã hiểu' $null $null
    $ok.Dock = 'Right'
    $ok.Add_Click({ $dlg.Close() })
    $bar.Controls.Add($ok)
    $dlg.Controls.Add($pad)
    $dlg.Controls.Add($bar)
    [void]$dlg.ShowDialog($form)
}

# Mo link web: uu tien qua Explorer (trinh duyet mac dinh cua nguoi dung dang dang nhap, KHONG chay trinh duyet
# voi quyen Admin), du phong bang lien ket mac dinh, roi cac trinh duyet pho bien. Tra ve $true neu mo duoc.
function Open-Url([string]$url) {
    if ($url -notmatch '^https?://') { return $false }
    try { Start-Process -FilePath (Join-Path $env:windir 'explorer.exe') -ArgumentList "`"$url`"" -ErrorAction Stop; return $true } catch { }
    try { Start-Process -FilePath $url -ErrorAction Stop; return $true } catch { }
    $browsers = @(
        (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe'),
        (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe'),
        (Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe'),
        (Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe'),
        (Join-Path $env:ProgramFiles 'Mozilla Firefox\firefox.exe'),
        (Join-Path $env:LOCALAPPDATA 'CocCoc\Browser\Application\browser.exe')
    )
    foreach ($b in $browsers) {
        if (Test-Path -LiteralPath $b) { try { Start-Process -FilePath $b -ArgumentList "`"$url`"" -ErrorAction Stop; return $true } catch { } }
    }
    try { Start-Process -FilePath "microsoft-edge:$url" -ErrorAction Stop; return $true } catch { }
    return $false
}
function Open-UrlUI([string]$url, [string]$label) {
    if (Open-Url $url) {
        $sync.Log.Enqueue(('[{0:HH:mm:ss}] Đã mở: {1}' -f (Get-Date), $label))
    } else {
        try { [Windows.Forms.Clipboard]::SetText($url) } catch { }
        $sync.Log.Enqueue(('[{0:HH:mm:ss}] Không tìm thấy trình duyệt để mở {1}. Đã sao chép link vào Clipboard - hãy dán vào trình duyệt: {2}' -f (Get-Date), $label, $url))
    }
}

function Invoke-Tool($t) {
    if ($t.Confirm) {
        $r = [Windows.Forms.MessageBox]::Show($t.Confirm, $t.Text, 'YesNo', 'Question')
        if ($r -ne 'Yes') { return }
    }
    if ($t.Job) { Add-Job $t.Job; return }
    # Thao tac lon: chay qua hang doi de tao diem khoi phuc truoc
    if ($t.RestorePoint) { Add-Job @{ Name = $t.Text; Kind = 'RunCmd'; File = $t.File; Args = $t.Args; RestorePoint = $true }; return }
    if ($t.File -match '^https?://') { Open-UrlUI $t.File $t.Text; return }
    try {
        if ($t.Args) { Start-Process -FilePath $t.File -ArgumentList $t.Args }
        else { Start-Process -FilePath $t.File }
        $sync.Log.Enqueue(('[{0:HH:mm:ss}] Đã mở: {1}' -f (Get-Date), $t.Text))
    } catch {
        $sync.Log.Enqueue(('[{0:HH:mm:ss}] Không mở được {1}: {2}' -f (Get-Date), $t.Text, $_.Exception.Message))
    }
}

# ------------------------------------------------------------------
# Giao dien
# ------------------------------------------------------------------
$fontUI    = New-Object Drawing.Font('Segoe UI', 10)
$fontBtn   = New-Object Drawing.Font('Segoe UI Semibold', 9)
$fontTitle = New-Object Drawing.Font('Segoe UI Semibold', 11.5)
$fontSec   = New-Object Drawing.Font('Segoe UI Semibold', 11)

$form = New-Object Windows.Forms.Form
$form.Text = "Bộ Công Cụ Windows v$AppVersion"
# Kich thuoc mac dinh: ca cua so 1203x895 (vung noi dung 1201x864 + thanh tieu de/vien)
$form.ClientSize = New-Object Drawing.Size(1201, 864)
$form.MinimumSize = New-Object Drawing.Size(700, 560)
$form.StartPosition = 'CenterScreen'
$form.Font = $fontUI
$form.BackColor = [Drawing.Color]::FromArgb(245, 247, 250)
$form.AutoScaleMode = 'None'   # Windows phong to ca cua so (xem phan DPI o dau file)

$header = New-Object Windows.Forms.Panel
$header.Dock = 'Top'; $header.Height = 64
$header.BackColor = [Drawing.Color]::FromArgb(30, 64, 175)
$title = New-Object Windows.Forms.Label
$title.Text = 'BỘ CÔNG CỤ WINDOWS'
$title.Font = $fontTitle; $title.ForeColor = 'White'
$title.AutoSize = $true
$sub = New-Object Windows.Forms.Label
$sub.Text = 'Cài đặt phần mềm  •  Gỡ cài đặt  •  Công cụ hệ thống'
$sub.ForeColor = [Drawing.Color]::FromArgb(191, 219, 254)
$sub.AutoSize = $true; $sub.Font = $fontUI
# Tieu de can phai
$titlePanel = New-Object Windows.Forms.Panel
$titlePanel.Dock = 'Right'
$titlePanel.Width = [Math]::Max($title.PreferredWidth, $sub.PreferredWidth) + 22
# Hai dong cung mot khung, can le phai de thang mep phai
foreach ($lb in @($title, $sub)) {
    $lb.AutoSize = $false
    $lb.TextAlign = 'TopRight'
    $lb.Width = $titlePanel.Width - 16
}
$title.Height = $title.PreferredHeight; $sub.Height = $sub.PreferredHeight
$title.Location = New-Object Drawing.Point(0, 11)
$sub.Location   = New-Object Drawing.Point(0, 36)
$titlePanel.Controls.AddRange(@($title, $sub))
$header.Controls.Add($titlePanel)

# --- Thuong hieu (goc phai header) ---
$logoB64 = 'iVBORw0KGgoAAAANSUhEUgAAAGYAAABkCAYAAAB0F0VpAAAACXBIWXMAAAsTAAALEwEAmpwYAAAAB3RJTUUH5wQDBDINtGgIpAAAAAd0RVh0QXV0aG9yAKmuzEgAAAAMdEVYdERlc2NyaXB0aW9uABMJISMAAAAKdEVYdENvcHlyaWdodACsD8w6AAAADnRFWHRDcmVhdGlvbiB0aW1lADX3DwkAAAAJdEVYdFNvZnR3YXJlAF1w/zoAAAALdEVYdERpc2NsYWltZXIAt8C0jwAAAAh0RVh0V2FybmluZwDAG+aHAAAAB3RFWHRTb3VyY2UA9f+D6wAAAAh0RVh0Q29tbWVudAD2zJa/AAAABnRFWHRUaXRsZQCo7tInAAAIm0lEQVR4nO2dvXMbxxmHH3PUXUEWriN07izW8WR4btNYbuOCd67ciZXjVIHaNKYqVx4ci9juQhWuBY7ttAKjKh3g/AOCZzAulWLfJY/k3d7eftwtSDwzGFE4YHdxv9t933c/33v37h0pk5UcAIfARF7I/w9GKlJoFpsZJ7fffC81YbKSHMhRNz8H9kcszlCcbWYU9TdGF0ZqxFN55TwMIZq4Ic5owkjNKIDjUQqQJlfiDC5MVlIAU+DxoBlvD2ebGcVgwuwE6cVZdGGykqfAKTtBevEoVsJZyQSogKNYedxn9mIkmpWcAAt2orhyGbTGiOt7zk4QHy6BPJgwWckhMOfhxiEhuATyzYy3QZoy8bhesxPFhytRIICNEXsy803ngXNDFPD0yrKSil3k7ssdUcBDmIFFWaG8PP3SP2Jx+wfdF5yEyUqmxBVljfLu5sD5fb35JnpH/mLoY9mUC6DazKgipb819BJGeoRfRSjHGXC6mbGIkPZWYi2MdLEsCOsSXwAnO0Hu0sfGnBNOlDVQbGacB0rv3mElTFZyCjwJlOdLlChOBr02B6CN5WbG0iVtH6RFmTh8tdGz7BRG7MozhwybeL6ZMe3zhdocgBzLPrisBFQzuQDmA9XMAvi7w/c+RnmfN7CpMZVDZrdZo2yJVVry9J2gfqxr83kkr2dZeeV+b42DYRRG4hXfAa41KrLtvCHSEXpK+N7pfVTcdZyVXADTzezuU5oSrX1ltafWBytRspIDsWOviT9kcAS8ykoqsVdJYurEnOLvhT21ECVH2YJQdsyWY2ApQ9/J0SiM1BbfLpeyq7mQnulXjDcfYB/4l9TWpGirMVPPdM+6DL10gn7tmU8onqXWtN0RJkBtuaTDNiU6XHAMzFMRp6nGFJ5pGoPHREXRPIE0eiOa3OXCI70XJmMvbXmnKJ99pF4+/Pkfzl89ykqq25O8h+aGMOKhuBriNQbbJMMFnZ7XZx/BN587liAcx1nJYjMbzym43ZT5uI6nbU2Y2K3OH5mIKJqvJeAdhVDCrDHf+IqOmCgxUTTVWBlfCSPNmGtAaaotBR3RfKKiADyRbqnBqdeY3COdynBtavpiwqJoTsZwoUMI87Jt/ENqS6szsQWigGpFfPsMe7MHV4NPrgNhJr9/2nZhS0TRFENnqGuMj/fRKIx4NI21ZctEAXg8dGenFiZ3/P6FIcovmt7cQlE0owgzcfz+3HAtv/3GFosCWyZMY/dLk83aclEA9ocMOKMIQ4PN+vAPjjkE4G+f+Pe9CYML49Q/ZpgmlN9+46/fw3f/dsklDN98HkSciX9J7PBZH3NpuNYYkH3x7daLk4cpSTd70sHogmnCXmuVvwfiDMIjBqyemi++Vf/+5Y/tn/nqB3jza5z8tRPyz1/ipB+CaOv8u+gS582v8NN/4+WfujhR1vnbsmvW2hmtxmhsmjWAP33gnsfj99uvBaw5QXugH9EeiwyGjTg/fhkv/0DiBI1x9jzWN04M13qLvWvWbuJjY0xBqZPYWyDO3HBt4pJn22xVLczKJVFDDNSYmQ2Ji7M0fDXoNF9t/JeOCR/SXFgvu6Vtzhj89ju8+V/r5bZO29wxu9beE11jlo4J501vit0yddkkyW+/q4mC/2kObNeGyYyuhr+1ydfCuD7hueHa3DHNUegQBcxD6LljtvO2C77CPDHMIKkc0xwcC1EgjjDLtgt70O4ZWNI4sifVPvnmzFKUVdsCW8/5ePO2C3V32fUmFoZryS0IqmMpCphrv/PsVdOy97owc8cMjtrcZlm85OSKx6aHKK3Tf6UZd11SMjddDCEMmCfEDT5ZroseooBa4dxrJpAlxnU4V8JIG7p2zKRocwIk3QvHdIPTU5TLjqUYPg+dnTA2HzbQNY20wF30YPQUBQw1omv6bwem+XhAOGHAMPlajFzhkbY3DqKUbQGl/M6pR3Gqrg/cGI/ZzDjPSla4PQn7KCNZNF2UtJ/jtt8KP3uOZn71Qy9RulZdn+C38q6zAtzZr0zWgzjdPOFjU1yU+OJYaDhkp45M+nsdK31NU7e/b+xhXC8vhTrzzCMWLy1uWuWZh9X9vSOMGCWfG/e4K/NExTnbzMzBYoB92y5sd3+KtTPGsWxH0oqIU3rmE4rnXTXFdtV1B1PbD7buiRnIFpQWW5ccoozhGPvJrFEbEc1NHwpgV0DVltz2w6ah5RP8Y4+ZPGmtSNU+BJ575tWXF8DEUhTjZyzpFYwad5EN4KFpOmuO5DeB6Jttn6G6WZYW5dGi+G4P9qLprEsTndv7ZiULwmxUaiWO5DlBxUMFYZq4FddbLy4ty1CgnBhfUdaomtlrgoqNMCHaV03vJ0fyz7k+tNRGqDWyUSlqC/peA4EBWwqAT102S7XaEDtwQS9RBnfpmoCI1RQrvfXZjDTCiVFWwWQTfXYqnxOuwGtUO5/MQFrApkvTePyILX2EOUCNUYfcQv4Ste3vPGCavZCpR1PCbpJqvXNuG30PXQhpb+oMvuVu5COFrR2dNlI7pmSFenqjnBlTO3C7IN42wt6igONZy5HF0bzk2qtauiYirneOEuSTAOUy4Wzsb+N8pO9A4mjq7u9bzPPgtMeWoyZ6D9XVE0wU8DydfGBxUiaoKOC51E/a0lR6iMeis2fahSCnk8tsxIqHd0BpEEPfRLBj48WVrgh3AFDKeMcpXQRbtSyFzFHe1H3mAtUpGXXtarAaU+eeNm2DdiNFEQaugrmK+LHDEFygtsZfDpVhNGE00vXhO4lhLFaovjyfiZBORBdGIzHPlPHOiunDCtVsVWMVYDBhNCJQQfwjr1wYXRDN4MJoxL0+Aa8VWSHQU1arlA6UG02YOuLF6dcQIiV/+nkSwtRxHOPvYoXq+FzgMAdgDJITpgnx7A64Xk9f/7vOguu18wvUHIB57PLFYCuEeYiMupHcjnZ2wiTKTphE+T9DqTbZLNAIRwAAAABJRU5ErkJggg=='
$logoSrc = [Drawing.Image]::FromStream((New-Object IO.MemoryStream(,[Convert]::FromBase64String($logoB64))))
# Icon cua so / thanh Taskbar lay tu logo
try {
    $icoBmp = New-Object Drawing.Bitmap(32, 32)
    $icoG = [Drawing.Graphics]::FromImage($icoBmp)
    $icoG.InterpolationMode = 'HighQualityBicubic'
    $icoG.DrawImage($logoSrc, 0, 0, 32, 32); $icoG.Dispose()
    $form.Icon = [Drawing.Icon]::FromHandle($icoBmp.GetHicon())
} catch { }
$logoBmp = New-Object Drawing.Bitmap(46, 46)
$gfx = [Drawing.Graphics]::FromImage($logoBmp)
$gfx.SmoothingMode = 'AntiAlias'; $gfx.InterpolationMode = 'HighQualityBicubic'
$gfx.FillEllipse([Drawing.Brushes]::White, 0, 0, 45, 45)
$gfx.DrawImage($logoSrc, 7, 7, 32, 32)
$gfx.Dispose()

$brandPanel = New-Object Windows.Forms.Panel
$brandPanel.Dock = 'Left'
$brandPanel.BackColor = $header.BackColor
$brandLogo = New-Object Windows.Forms.PictureBox
$brandLogo.Image = $logoBmp; $brandLogo.SizeMode = 'Normal'
$brandLogo.Size = New-Object Drawing.Size(46, 46); $brandLogo.Location = New-Object Drawing.Point(16, 9)
$brandName = New-Object Windows.Forms.Label
$brandName.Text = 'Blog Chia Sẻ Kiến Thức'
$brandName.Font = New-Object Drawing.Font('Segoe UI Semibold', 13)
$brandName.ForeColor = 'White'; $brandName.AutoSize = $true
$brandName.Location = New-Object Drawing.Point(70, 8)
$brandUrl = New-Object Windows.Forms.LinkLabel
$brandUrl.Text = 'https://blogchiasekienthuc.com/'
$brandUrl.Font = New-Object Drawing.Font('Segoe UI', 9)
$brandUrl.AutoSize = $true
$brandUrl.LinkColor = [Drawing.Color]::FromArgb(191, 219, 254)
$brandUrl.ActiveLinkColor = 'White'
$brandUrl.LinkBehavior = 'HoverUnderline'
$brandUrl.Location = New-Object Drawing.Point(72, 36)
$brandUrl.Add_LinkClicked({ Open-UrlUI 'https://blogchiasekienthuc.com/' 'Blog Chia Sẻ Kiến Thức' })
$brandPanel.Controls.AddRange(@($brandLogo, $brandName, $brandUrl))
$brandPanel.Width = 72 +[Math]::Max($brandName.PreferredWidth, $brandUrl.PreferredWidth + 2) + 20
$header.Controls.Add($brandPanel)

function New-ToolButton($text, $color, $tag) {
    $b = New-Object Windows.Forms.Button
    $b.Text = $text
    $b.UseMnemonic = $false   # hien dung ky tu "&" trong ten nut
    # Kich thuoc chuan 148x30; nut co chu dai se tu rong ra de khong bi xuong dong
    $tw = [Windows.Forms.TextRenderer]::MeasureText($text, $fontBtn, [Drawing.Size]::Empty, [Windows.Forms.TextFormatFlags]::NoPrefix).Width + 20
    $b.Size = New-Object Drawing.Size([Math]::Max(148, $tw), 30)
    $b.Margin = New-Object Windows.Forms.Padding(5)
    $b.FlatStyle = 'Flat'
    $b.FlatAppearance.BorderSize = 0
    # Tat ca nut dung chung mau #1f2640, chu trang
    $b.BackColor = [Drawing.ColorTranslator]::FromHtml('#1f2640')
    $b.FlatAppearance.MouseOverBackColor = [Drawing.ColorTranslator]::FromHtml('#34406b')
    $b.FlatAppearance.MouseDownBackColor = [Drawing.ColorTranslator]::FromHtml('#141a2e')
    $b.ForeColor = 'White'
    $b.Font = $fontBtn
    $b.Cursor = 'Hand'
    $b.Tag = $tag
    return $b
}

function New-Flow {
    $f = New-Object Windows.Forms.FlowLayoutPanel
    $f.Dock = 'Fill'; $f.AutoScroll = $true
    $f.Padding = New-Object Windows.Forms.Padding(12)
    $f.BackColor = 'White'
    return $f
}

function Add-Section($flow, $text) {
    $l = New-Object Windows.Forms.Label
    $l.Text = $text; $l.Font = $fontSec
    $l.ForeColor = [Drawing.Color]::FromArgb(30, 41, 59)
    $l.AutoSize = $false; $l.Width = 880; $l.Height = 30
    $l.TextAlign = 'BottomLeft'
    $l.Margin = New-Object Windows.Forms.Padding(6, 10, 6, 2)
    $l.UseMnemonic = $false
    # Ep xuong dong truoc tieu de, de tieu de luon nam dau hang (ke ca khi phong to cua so)
    if ($flow.Controls.Count -gt 0) { $flow.SetFlowBreak($flow.Controls[$flow.Controls.Count - 1], $true) }
    $flow.Controls.Add($l)
    $flow.SetFlowBreak($l, $true)
}

$tabs = New-Object Windows.Forms.TabControl
$tabs.Dock = 'Fill'
$tabs.Padding = New-Object Drawing.Point(18, 6)
# Tab dang khoi mau: Cai dat (xanh la), Go cai dat (do), He thong (xanh duong)
$tabs.DrawMode = 'OwnerDrawFixed'
$tabs.SizeMode = 'Fixed'
$tabs.ItemSize = New-Object Drawing.Size(165, 44)
$tabColors = @(
    [Drawing.Color]::FromArgb(22, 163, 74),
    [Drawing.Color]::FromArgb(220, 38, 38),
    [Drawing.Color]::FromArgb(37, 99, 235),
    [Drawing.Color]::FromArgb(13, 148, 136),
    [Drawing.Color]::FromArgb(124, 58, 237)
)
$fontTabOn  = New-Object Drawing.Font('Segoe UI Semibold', 11.5)
$fontTabOff = New-Object Drawing.Font('Segoe UI', 11)
$tabs.Add_DrawItem({
    param($s, $e)
    $g = $e.Graphics
    $g.SmoothingMode = 'AntiAlias'
    $g.TextRenderingHint = 'ClearTypeGridFit'
    $i = $e.Index
    $base = $tabColors[$i % $tabColors.Count]
    $sel = ($s.SelectedIndex -eq $i)
    # Xoa nen o tab
    $bg = New-Object Drawing.SolidBrush($form.BackColor)
    $g.FillRectangle($bg, $e.Bounds); $bg.Dispose()
    $r = $e.Bounds
    $rect = New-Object Drawing.Rectangle(($r.X + 3), ($r.Y + 3), ($r.Width - 6), ($r.Height - 3))
    if ($sel) {
        $fill = $base; $font = $fontTabOn
    } else {
        # Nhat mau ~28% ve phia trang cho tab khong duoc chon
        $fill = [Drawing.Color]::FromArgb(
            [int]($base.R + (255 - $base.R) * 0.28),
            [int]($base.G + (255 - $base.G) * 0.28),
            [int]($base.B + (255 - $base.B) * 0.28))
        $font = $fontTabOff
    }
    $br = New-Object Drawing.SolidBrush($fill)
    $g.FillRectangle($br, $rect); $br.Dispose()
    $fmt = New-Object Drawing.StringFormat
    $fmt.Alignment = 'Center'; $fmt.LineAlignment = 'Center'
    $g.DrawString($s.TabPages[$i].Text, $font, [Drawing.Brushes]::White, [Drawing.RectangleF]$rect, $fmt)
    $fmt.Dispose()
})
$tabs.Add_SelectedIndexChanged({ $tabs.Invalidate() })

# --- Tab Cai dat ---
$tabInstall = New-Object Windows.Forms.TabPage; $tabInstall.Text = 'Cài đặt'
$flowI = New-Flow
$groups = [ordered]@{
    'Bộ gõ tiếng Việt'      = @('UniKey', 'EVKey')
    'Microsoft Office'      = @('Office 2019', 'Office 2021', 'Office 365')
    'PDF & soạn thảo'       = @('Foxit Reader (đọc file PDF)', 'Notepad++')
    'Nén / giải nén'        = @('WinRAR', 'WinZip')
    'Điều khiển từ xa'      = @('UltraViewer', 'AnyDesk', 'TeamViewer')
    'Trình duyệt'           = @('Google Chrome', 'Firefox', 'Cốc Cốc')
    'AI & Liên lạc'         = @('ChatGPT', 'Claude', 'Gemini', 'Zalo', 'Telegram', 'Zoom')
}
$green = [Drawing.Color]::FromArgb(22, 163, 74)

# (5) Chu thich khi re chuot
$toolTip = New-Object Windows.Forms.ToolTip
$toolTip.AutoPopDelay = 20000
$toolTip.InitialDelay = 400
$toolTip.ReshowDelay = 150

$colNavy     = [Drawing.ColorTranslator]::FromHtml('#1f2640')
$colNavyHov  = [Drawing.ColorTranslator]::FromHtml('#34406b')
$colSel      = [Drawing.ColorTranslator]::FromHtml('#15803d')
$colSelHov   = [Drawing.ColorTranslator]::FromHtml('#16a34a')
$script:installButtons = New-Object System.Collections.ArrayList
$script:selectedApps   = New-Object System.Collections.ArrayList
$script:multiMode      = $false
$script:installedMap   = @{}

# (4) Nhan biet phan mem da cai
function Get-InstalledMap {
    $paths = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $entries = @(Get-ItemProperty $paths -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName } | Select-Object DisplayName, DisplayVersion)
    $appx = $null
    $map = @{}
    foreach ($a in $installApps) {
        $found = $false; $ver = ''
        if ($a.Detect) {
            $e = $entries | Where-Object { $_.DisplayName -match $a.Detect } | Select-Object -First 1
            if ($e) { $found = $true; $ver = "$($e.DisplayVersion)" }
        }
        if (-not $found -and $a.DetectPath) {
            $p = Join-Path $env:ProgramFiles $a.DetectPath
            if (Test-Path $p) { $found = $true; $ver = "$((Get-Item $p).VersionInfo.ProductVersion)".Trim() }
        }
        if (-not $found -and $a.DetectAppx) {
            if ($null -eq $appx) { try { $appx = @(Get-AppxPackage -ErrorAction Stop) } catch { $appx = @() } }
            $x = $appx | Where-Object { $_.Name -like $a.DetectAppx } | Select-Object -First 1
            if ($x) { $found = $true; $ver = "$($x.Version)" }
        }
        if ($found) { $map[$a.Name] = $ver }
    }
    return $map
}

function Get-InstallTip($app) {
    $src = $app.Url
    if ($app.Page) { $src = $app.Page }
    $hostName = ''
    if ($app.Kind -eq 'Office') { $hostName = 'officecdn.microsoft.com (Microsoft)' }
    elseif ($app.Kind -eq 'Store') { $hostName = 'Microsoft Store' }
    elseif ($src) { try { $hostName = ([Uri]$src).Host } catch { } }
    $how = switch ($app.Kind) {
        'Portable' { 'giải nén vào Program Files, tạo lối tắt Desktop' }
        'Office'   { 'Office Deployment Tool của Microsoft (3-4 GB)' }
        'Store'    { 'cài từ Microsoft Store qua winget' }
        default    { if ($app.Args) { 'tự động, không cần bấm gì' } else { 'mở trình cài để bạn bấm tiếp' } }
    }
    $lines = @("Tải từ: $hostName", "Cài đặt: $how")
    if ($app.Signer -or $app.Kind -eq 'Office') { $lines += 'Kiểm tra chữ ký số của hãng trước khi cài' }
    if ($app.Winget) { $lines += "Dự phòng: winget ($($app.Winget))" }
    if ($script:installedMap.ContainsKey($app.Name)) {
        $v = $script:installedMap[$app.Name]
        $lines += $(if ($v) { "✓ Đã cài trên máy - phiên bản $v" } else { '✓ Đã cài trên máy' })
    }
    return ($lines -join "`n")
}

function Update-InstallButton($b) {
    $app = $b.Tag
    $sel = $script:selectedApps -contains $app.Name
    $t = "Cài $($app.Name)"
    if ($script:multiMode) { $t = $(if ($sel) { '☑ ' } else { '☐ ' }) + $t }
    if ($script:installedMap.ContainsKey($app.Name)) { $t += '  ✓' }
    $b.Text = $t
    if ($sel) { $b.BackColor = $colSel; $b.FlatAppearance.MouseOverBackColor = $colSelHov }
    else { $b.BackColor = $colNavy; $b.FlatAppearance.MouseOverBackColor = $colNavyHov }
    $toolTip.SetToolTip($b, (Get-InstallTip $app))
}
function Update-InstalledMarks {
    $script:installedMap = Get-InstalledMap
    foreach ($b in $script:installButtons) { Update-InstallButton $b }
}

# (3) Chon nhieu phan mem
Add-Section $flowI 'Cài nhanh nhiều phần mềm'
$bMulti = New-ToolButton 'Thoát chế độ chọn nhiều' $null $null
$bMulti.Text = 'Chọn nhiều phần mềm'
$bInstallSel = New-ToolButton 'Cài các mục đã chọn (00)' $null $null
$bClearSel = New-ToolButton 'Bỏ chọn tất cả' $null $null
$bSelMissing = New-ToolButton 'Chọn các mục chưa cài' $null $null
foreach ($x in @($bInstallSel, $bClearSel, $bSelMissing)) { $x.Visible = $false }
$lblMulti = New-Object Windows.Forms.Label
$lblMulti.AutoSize = $true; $lblMulti.ForeColor = [Drawing.Color]::FromArgb(100, 116, 139)
$lblMulti.Margin = New-Object Windows.Forms.Padding(8, 12, 6, 4)
$lblMulti.Text = 'Dấu ✓ cạnh tên = phần mềm đã có trên máy. Rê chuột lên nút để xem nguồn tải.'

function Update-MultiBar {
    $n = $script:selectedApps.Count
    $bInstallSel.Text = "Cài các mục đã chọn ($n)"
    $bInstallSel.Enabled = ($n -gt 0)
    foreach ($x in @($bInstallSel, $bClearSel, $bSelMissing)) { $x.Visible = $script:multiMode }
    if ($script:multiMode) {
        $bMulti.Text = 'Thoát chế độ chọn nhiều'
        $lblMulti.Text = 'Bấm vào các nút phần mềm bên dưới để chọn/bỏ chọn, rồi bấm "Cài các mục đã chọn".'
    } else {
        $bMulti.Text = 'Chọn nhiều phần mềm'
        $lblMulti.Text = 'Dấu ✓ cạnh tên = phần mềm đã có trên máy. Rê chuột lên nút để xem nguồn tải.'
    }
}
function Set-MultiMode([bool]$on) {
    $script:multiMode = $on
    if (-not $on) { $script:selectedApps.Clear() }
    foreach ($b in $script:installButtons) { Update-InstallButton $b }
    Update-MultiBar
}
$bMulti.Add_Click({ Set-MultiMode (-not $script:multiMode) })
$bClearSel.Add_Click({ $script:selectedApps.Clear(); foreach ($b in $script:installButtons) { Update-InstallButton $b }; Update-MultiBar })
$bSelMissing.Add_Click({
    # Chon cac phan mem chua cai (tru Office vi dung luong lon va can ban quyen)
    $script:selectedApps.Clear()
    foreach ($b in $script:installButtons) {
        $a = $b.Tag
        if (-not $script:installedMap.ContainsKey($a.Name) -and $a.Kind -ne 'Office') { [void]$script:selectedApps.Add($a.Name) }
    }
    foreach ($b in $script:installButtons) { Update-InstallButton $b }
    Update-MultiBar
})
$bInstallSel.Add_Click({
    $apps = @($script:installButtons | ForEach-Object { $_.Tag } | Where-Object { $script:selectedApps -contains $_.Name })
    if ($apps.Count -eq 0) { return }
    $list = ($apps | ForEach-Object { "   • $($_.Name)" + $(if ($script:installedMap.ContainsKey($_.Name)) { '  (đã có - sẽ cài lại/cập nhật)' } else { '' }) }) -join "`n"
    $msg = "Sẽ tải và cài lần lượt $($apps.Count) phần mềm:`n`n$list"
    if ($apps | Where-Object { $_.Kind -eq 'Office' }) { $msg += "`n`nLưu ý Office: dung lượng 3-4 GB, cần bản quyền để kích hoạt, nên gỡ bản Office cũ trước." }
    $msg += "`n`nMột số phần mềm sẽ mở trình cài để bạn bấm tiếp. Tiếp tục?"
    $r = [Windows.Forms.MessageBox]::Show($msg, 'Cài nhiều phần mềm', 'YesNo', 'Question')
    if ($r -ne 'Yes') { return }
    foreach ($a in $apps) { $j = $a.Clone(); $j.Confirm = $false; Add-Job $j }
    $sync.Log.Enqueue(('[{0:HH:mm:ss}] Đã xếp hàng {1} phần mềm để cài lần lượt.' -f (Get-Date), $apps.Count))
    Set-MultiMode $false
})
$flowI.Controls.AddRange(@($bMulti, $bSelMissing, $bInstallSel, $bClearSel, $lblMulti))
$toolTip.SetToolTip($bInstallSel, 'Tải và cài lần lượt tất cả phần mềm đã chọn.')

foreach ($g in $groups.Keys) {
    Add-Section $flowI $g
    foreach ($n in $groups[$g]) {
        $app = $installApps | Where-Object { $_.Name -eq $n } | Select-Object -First 1
        # Do rong du cho ca dau chon (☑) va dau da cai (✓)
        $b = New-ToolButton "☑ Cài $n  ✓" $green $app
        $b.Add_Click({
            if ($script:multiMode) {
                $nm = $this.Tag.Name
                if ($script:selectedApps -contains $nm) { $script:selectedApps.Remove($nm) } else { [void]$script:selectedApps.Add($nm) }
                Update-InstallButton $this
                Update-MultiBar
            } else { Add-Job $this.Tag }
        })
        [void]$script:installButtons.Add($b)
        $flowI.Controls.Add($b)
    }
}
Update-InstalledMarks
Update-MultiBar
$tabInstall.Controls.Add($flowI)

# --- Tab Go cai dat ---
$tabUninstall = New-Object Windows.Forms.TabPage; $tabUninstall.Text = 'Gỡ cài đặt'
$flowU = New-Flow
Add-Section $flowU 'Công cụ gỡ cài đặt có sẵn của Windows'
$red = [Drawing.Color]::FromArgb(220, 38, 38)
foreach ($t in $uninstallTools) {
    $b = New-ToolButton $t.Text $red $t
    $b.Add_Click({ Invoke-Tool $this.Tag })
    $flowU.Controls.Add($b)
}

Add-Section $flowU 'Autodesk (AutoCAD, Revit, 3ds Max, Inventor...)'
$bAdsk = New-ToolButton 'Gỡ sạch Autodesk' $red $null
$bAdsk.Add_Click({
    $paths = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $found = @(Get-ItemProperty $paths -ErrorAction SilentlyContinue | Where-Object { ($_.Publisher -like 'Autodesk*' -or $_.DisplayName -like 'Autodesk*') -and $_.DisplayName } | Select-Object -ExpandProperty DisplayName -Unique | Sort-Object)
    if ($found.Count -gt 0) {
        $list = ($found | Select-Object -First 15 | ForEach-Object { "   • $_" }) -join "`n"
        if ($found.Count -gt 15) { $list += "`n   ... và $($found.Count - 15) mục khác" }
    } else { $list = '   (Không thấy sản phẩm nào trong danh sách cài đặt - sẽ chỉ dọn phần còn sót lại)' }
    $msg = "Tìm thấy $($found.Count) mục Autodesk:`n$list`n`n" +
           "Công cụ sẽ:`n" +
           "  1. Gỡ cài đặt toàn bộ sản phẩm Autodesk`n" +
           "  2. Xóa dịch vụ, tác vụ hẹn giờ, quy tắc tường lửa của Autodesk`n" +
           "  3. Xóa dòng chặn Autodesk trong file hosts (có sao lưu)`n" +
           "  4. Xóa file bản quyền FLEXnet (adsk*), thư mục Autodesk của mọi tài khoản, thư mục %TEMP%`n" +
           "  5. Xóa khóa Registry Autodesk`n`n" +
           "CẢNH BÁO: thao tác KHÔNG THỂ hoàn tác. Bản vẽ/tệp cấu hình riêng nằm trong các thư mục Autodesk sẽ bị xóa - hãy sao lưu trước.`n`n" +
           "Đóng tất cả phần mềm Autodesk rồi bấm Yes để tiếp tục."
    $r = [Windows.Forms.MessageBox]::Show($msg, 'Gỡ sạch Autodesk', 'YesNo', 'Warning')
    if ($r -eq 'Yes') { Add-Job @{ Name = 'Gỡ sạch Autodesk'; Kind = 'AutodeskClean' } }
})
$flowU.Controls.Add($bAdsk)
$bMsFix = New-ToolButton 'Công cụ sửa lỗi gỡ cài đặt (Microsoft)' $red @{ Text = 'Microsoft Program Install and Uninstall'; File = 'https://aka.ms/Program_Install_and_Uninstall' }
$bMsFix.Add_Click({ Invoke-Tool $this.Tag })
$flowU.Controls.Add($bMsFix)
$bAdskGuide = New-ToolButton 'Xem hướng dẫn chi tiết' $red @{ Text = 'Hướng dẫn gỡ Autodesk'; File = 'https://shop.blogchiasekienthuc.com/cach-go-bo-sach-se-cac-phan-mem-cua-autodesk/' }
$bAdskGuide.Add_Click({ Invoke-Tool $this.Tag })
$flowU.Controls.Add($bAdskGuide)
$bAdskTips = New-ToolButton 'Gỡ chưa sạch? Xem gợi ý' $red $null
$bAdskTips.Add_Click({ Show-AdskTips })
$flowU.Controls.Add($bAdskTips)

Add-Section $flowU 'Microsoft Office'
$bOffRm1 = New-ToolButton 'Gỡ sạch Office - Cách 1' $red $null
$bOffRm1.Add_Click({
    $r = [Windows.Forms.MessageBox]::Show("Cách 1: dùng Office Deployment Tool chính thức của Microsoft để gỡ TOÀN BỘ Office cài dạng Click-to-Run (Office 2013 - 2021, LTSC 2024, Microsoft 365), kể cả Visio/Project.`n`n- Word, Excel, Outlook... sẽ bị đóng - hãy lưu tài liệu trước`n- Dữ liệu (tài liệu, email PST) KHÔNG bị xóa`n`nNếu máy cài Office 2010/2013 bản MSI cũ, hãy dùng Cách 2.`n`nTiếp tục?", 'Gỡ sạch Office - Cách 1', 'YesNo', 'Warning')
    if ($r -eq 'Yes') { Add-Job @{ Name = 'Gỡ sạch Office (Cách 1)'; Kind = 'OfficeRemoveAll' } }
})
$bOffRm2 = New-ToolButton 'Gỡ sạch Office - Cách 2 (Microsoft)' $red $null
$bOffRm2.Add_Click({
    try {
        Start-Process 'ms-contact-support://smc-to-emerald/SARA-UninstallOffice'
        $sync.Log.Enqueue(('[{0:HH:mm:ss}] Đã mở công cụ gỡ Office của Microsoft (ứng dụng Get Help). Làm theo hướng dẫn trên màn hình, chọn phiên bản Office cần gỡ.' -f (Get-Date)))
    } catch {
        [void](Open-Url 'https://support.microsoft.com/office/uninstall-office-from-a-pc-9dd49b83-264a-477a-8fcc-2fdf5dbf61d8')
        $sync.Log.Enqueue(('[{0:HH:mm:ss}] Máy không có ứng dụng Get Help - đã mở trang hướng dẫn gỡ Office của Microsoft.' -f (Get-Date)))
    }
})
$bOffGuide = New-ToolButton 'Xem hướng dẫn chi tiết' $red @{ Text = 'Hướng dẫn Office'; File = 'https://shop.blogchiasekienthuc.com/cach-xoa-key-office-tren-may-tinh-windows/' }
$bOffGuide.Add_Click({ Invoke-Tool $this.Tag })
$flowU.Controls.AddRange(@($bOffRm1, $bOffRm2, $bOffGuide))

$tabUninstall.Controls.Add($flowU)

# --- Tab He thong ---
$tabSystem = New-Object Windows.Forms.TabPage; $tabSystem.Text = 'Hệ thống'
$flowS = New-Flow
$blue   = [Drawing.Color]::FromArgb(37, 99, 235)
$orange = [Drawing.Color]::FromArgb(234, 88, 12)
$slate  = [Drawing.Color]::FromArgb(71, 85, 105)

Add-Section $flowS 'Thời gian'
$bTime = New-ToolButton 'Đặt lại giờ hệ thống' $blue $null
$chkVN = New-Object Windows.Forms.CheckBox
$chkVN.Text = 'Đặt múi giờ Việt Nam (UTC+7)'; $chkVN.Checked = $true
$chkVN.AutoSize = $true; $chkVN.Margin = New-Object Windows.Forms.Padding(10, 10, 6, 6)
$bTime.Add_Click({
    Add-Job @{ Name = 'Đặt lại giờ hệ thống'; Kind = 'TimeSync'; SetVN = $chkVN.Checked }
})
$flowS.Controls.Add($bTime); $flowS.Controls.Add($chkVN)


Add-Section $flowS 'Giao diện & tiện ích'
function Set-Wallpaper([string]$path) {
    # Kieu hien thi "Fill" (lap day man hinh)
    Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name WallpaperStyle -Value '10'
    Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name TileWallpaper -Value '0'
    # SPI_SETDESKWALLPAPER = 20; SPIF_UPDATEINIFILE | SPIF_SENDCHANGE = 3
    return [Native.Wall]::SystemParametersInfo(20, 0, $path, 3)
}
$bWall = New-ToolButton 'Thay đổi hình nền' $blue $null
$bWall.Add_Click({
    $ofd = New-Object Windows.Forms.OpenFileDialog
    $ofd.Title = 'Chọn ảnh làm hình nền'
    $ofd.Filter = 'Hình ảnh (*.jpg;*.jpeg;*.png;*.bmp)|*.jpg;*.jpeg;*.png;*.bmp'
    $ofd.InitialDirectory = [Environment]::GetFolderPath('MyPictures')
    if ($ofd.ShowDialog($form) -eq 'OK') {
        if (Set-Wallpaper $ofd.FileName) { $sync.Log.Enqueue(('[{0:HH:mm:ss}] Đã đổi hình nền: {1}' -f (Get-Date), $ofd.FileName)) }
        else { $sync.Log.Enqueue(('[{0:HH:mm:ss}] Không đổi được hình nền.' -f (Get-Date))) }
    }
})
$bWallReset = New-ToolButton 'Khôi phục hình nền mặc định' $blue $null
$bWallReset.Add_Click({
    $def = Join-Path $env:windir 'Web\Wallpaper\Windows\img0.jpg'
    if (-not (Test-Path $def)) { $def = Get-ChildItem (Join-Path $env:windir 'Web\Wallpaper\Windows') -Filter *.jpg -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName }
    if ($def -and (Set-Wallpaper $def)) { $sync.Log.Enqueue(('[{0:HH:mm:ss}] Đã khôi phục hình nền mặc định của Windows.' -f (Get-Date))) }
    else { $sync.Log.Enqueue(('[{0:HH:mm:ss}] Không tìm thấy hình nền mặc định của Windows.' -f (Get-Date))) }
})
$bRun = New-ToolButton 'Mở hộp thoại Run' $blue $null
$bRun.Add_Click({
    (New-Object -ComObject Shell.Application).FileRun()
    $sync.Log.Enqueue(('[{0:HH:mm:ss}] Đã mở: Hộp thoại Run' -f (Get-Date)))
})
$bReg = New-ToolButton 'Mở Regedit' $blue @{ Text = 'Registry Editor'; File = 'regedit.exe' }
$bReg.Add_Click({ Invoke-Tool $this.Tag })
$bIcons = New-ToolButton 'Cài đặt icon Desktop' $blue @{ Text = 'Cài đặt icon Desktop'; File = 'rundll32.exe'; Args = 'shell32.dll,Control_RunDLL desk.cpl,,0' }
$bIcons.Add_Click({ Invoke-Tool $this.Tag })
$bCpl = New-ToolButton 'Mở Control Panel' $blue @{ Text = 'Control Panel'; File = 'control.exe' }
$bCpl.Add_Click({ Invoke-Tool $this.Tag })
$flowS.Controls.AddRange(@($bWall, $bWallReset, $bRun, $bReg, $bIcons, $bCpl))

# --- Ban quyen Windows / Office ---
function Read-ProductKey([string]$title) {
    Add-Type -AssemblyName Microsoft.VisualBasic
    $k = [Microsoft.VisualBasic.Interaction]::InputBox("Nhập key bản quyền (25 ký tự, dạng XXXXX-XXXXX-XXXXX-XXXXX-XXXXX):", $title, '')
    $k = $k.Trim().ToUpperInvariant()
    if (-not $k) { return $null }
    if ($k -notmatch '^[A-Z0-9]{5}(-[A-Z0-9]{5}){4}$') {
        [void][Windows.Forms.MessageBox]::Show('Key không đúng định dạng XXXXX-XXXXX-XXXXX-XXXXX-XXXXX.', $title, 'OK', 'Error')
        return $null
    }
    return $k
}
function New-LicenseButton($text, [scriptblock]$onClick) {
    $b = New-ToolButton $text $blue $null
    $b.Add_Click($onClick)
    $flowS.Controls.Add($b)
}

Add-Section $flowS 'Bản quyền Windows'
New-LicenseButton 'Xem thông tin key Windows' { Add-Job @{ Name = 'Xem key Windows'; Kind = 'License'; Action = 'WinStatus' } }
New-LicenseButton 'Xóa key Windows - Cách 1' {
    $r = [Windows.Forms.MessageBox]::Show("Cách 1 (theo bài hướng dẫn):`n  slmgr /upk   - gỡ key đang cài`n  slmgr /cpky  - xóa key khỏi Registry`n  slmgr /rearm - đặt lại trạng thái kích hoạt`n`nSau khi xóa, Windows sẽ ở trạng thái CHƯA KÍCH HOẠT cho đến khi bạn nhập key mới.`n`nTiếp tục?", 'Xóa key Windows - Cách 1', 'YesNo', 'Warning')
    if ($r -eq 'Yes') { Add-Job @{ Name = 'Xóa key Windows (Cách 1)'; Kind = 'License'; Action = 'WinRemove1'; Rearm = $true } }
}
New-LicenseButton 'Xóa key Windows - Cách 2 (KMS)' {
    $r = [Windows.Forms.MessageBox]::Show("Cách 2 - dành cho máy từng dùng công cụ kích hoạt KMS (KMSAuto, KMSpico, AutoPico...):`n  - Gỡ key và xóa key khỏi Registry`n  - Xóa máy chủ KMS đã cấu hình (slmgr /ckms)`n  - Xóa tác vụ hẹn giờ, dịch vụ và thư mục của công cụ kích hoạt lậu`n`nSau khi xóa, Windows sẽ ở trạng thái CHƯA KÍCH HOẠT cho đến khi bạn nhập key mới.`n`nTiếp tục?", 'Xóa key Windows - Cách 2', 'YesNo', 'Warning')
    if ($r -eq 'Yes') { Add-Job @{ Name = 'Xóa key Windows (Cách 2)'; Kind = 'License'; Action = 'WinRemove2' } }
}
New-LicenseButton 'Nhập key Windows mới' {
    $k = Read-ProductKey 'Nhập key Windows'
    if ($k) { Add-Job @{ Name = 'Kích hoạt Windows'; Kind = 'License'; Action = 'WinInstall'; Key = $k } }
}
New-LicenseButton 'Mở trang Kích hoạt Windows' { Invoke-Tool @{ Text = 'Trang Kích hoạt Windows'; File = 'ms-settings:activation' } }
New-LicenseButton 'Hướng dẫn xóa key Windows' { Invoke-Tool @{ Text = 'Hướng dẫn xóa key Windows'; File = 'https://shop.blogchiasekienthuc.com/cach-xoa-key-windows-tren-may-tinh/' } }

Add-Section $flowS 'Bản quyền Office'
New-LicenseButton 'Xem thông tin key Office' { Add-Job @{ Name = 'Xem key Office'; Kind = 'License'; Action = 'OfficeStatus' } }
New-LicenseButton 'Xóa key Office - Cách 1' {
    $r = [Windows.Forms.MessageBox]::Show("Cách 1: tự động tìm và gỡ TẤT CẢ key Office đang cài bằng OSPP.VBS (/dstatus rồi /unpkey).`n`nOffice sẽ ở trạng thái chưa kích hoạt cho đến khi bạn nhập key mới.`n`nTiếp tục?", 'Xóa key Office - Cách 1', 'YesNo', 'Warning')
    if ($r -eq 'Yes') { Add-Job @{ Name = 'Xóa key Office (Cách 1)'; Kind = 'License'; Action = 'OfficeRemove1' } }
}
New-LicenseButton 'Xóa key Office - Cách 2 (sạch)' {
    $r = [Windows.Forms.MessageBox]::Show("Cách 2 - xóa sạch, dùng khi Cách 1 chưa hiệu quả, hoặc máy dùng Microsoft 365 / từng kích hoạt KMS:`n  - Gỡ tất cả key Office (như Cách 1)`n  - Xóa máy chủ KMS đã cấu hình cho Office`n  - Xóa giấy phép lưu tạm và ĐĂNG XUẤT tài khoản Microsoft trong Office`n`nCông cụ sẽ ĐÓNG Word, Excel, PowerPoint, Outlook... - hãy lưu tài liệu trước.`n`nTiếp tục?", 'Xóa key Office - Cách 2', 'YesNo', 'Warning')
    if ($r -eq 'Yes') { Add-Job @{ Name = 'Xóa key Office (Cách 2)'; Kind = 'License'; Action = 'OfficeRemove2' } }
}
New-LicenseButton 'Nhập key Office mới' {
    $k = Read-ProductKey 'Nhập key Office'
    if ($k) { Add-Job @{ Name = 'Kích hoạt Office'; Kind = 'License'; Action = 'OfficeInstall'; Key = $k } }
}
New-LicenseButton 'Hướng dẫn xóa key Office' { Invoke-Tool @{ Text = 'Hướng dẫn xóa key Office'; File = 'https://shop.blogchiasekienthuc.com/cach-xoa-key-office-tren-may-tinh-windows/' } }

# --- Xem & sao luu key ---
function Get-OemKey {
    try { $k = (Get-CimInstance -ClassName SoftwareLicensingService -ErrorAction Stop).OA3xOriginalProductKey } catch { $k = $null }
    if ($k) { return $k.Trim() } else { return $null }
}
function Get-InstalledWinKey {
    # Giai ma key tu DigitalProductId (Windows 8/10/11)
    try { $d = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop).DigitalProductId } catch { return $null }
    if (-not $d -or $d.Length -lt 67) { return $null }
    $key = [byte[]]$d[52..66]
    $isWin8 = [int][Math]::Truncate($key[14] / 6) -band 1
    $key[14] = ($key[14] -band 0xF7) -bor (($isWin8 -band 2) * 4)
    $chars = 'BCDFGHJKMPQRTVWXY2346789'
    $out = ''; $last = 0
    for ($i = 24; $i -ge 0; $i--) {
        $cur = 0
        for ($j = 14; $j -ge 0; $j--) {
            $cur = $cur * 256 + $key[$j]
            $key[$j] = [byte][Math]::Floor($cur / 24)
            $cur = $cur % 24
        }
        $out = $chars[$cur] + $out
        $last = $cur
    }
    if ($isWin8 -eq 1) { $out = $out.Substring(1).Insert($last, 'N') }
    return ($out.Substring(0, 5), $out.Substring(5, 5), $out.Substring(10, 5), $out.Substring(15, 5), $out.Substring(20, 5)) -join '-'
}
function Show-KeyDialog($title, $key, $note) {
    if (-not $key) {
        [void][Windows.Forms.MessageBox]::Show($note, $title, 'OK', 'Information'); return
    }
    $r = [Windows.Forms.MessageBox]::Show("$key`n`n$note`n`nBấm Yes để sao chép key vào bộ nhớ tạm (Clipboard).", $title, 'YesNo', 'Information')
    if ($r -eq 'Yes') { [Windows.Forms.Clipboard]::SetText($key); $sync.Log.Enqueue(('[{0:HH:mm:ss}] Đã sao chép key vào Clipboard.' -f (Get-Date))) }
}

Add-Section $flowS 'Xem & sao lưu key'
New-LicenseButton 'Xem key Windows gốc (BIOS)' {
    $k = Get-OemKey
    Show-KeyDialog 'Key Windows gốc (BIOS/OEM)' $k $(if ($k) { 'Đây là key Windows bản quyền do nhà sản xuất (Dell, HP, Lenovo, Asus...) gắn sẵn trong BIOS của máy. Có thể dùng lại key này khi cài lại Windows cùng phiên bản.' } else { 'Máy này KHÔNG có key Windows gắn trong BIOS (thường gặp ở máy tự lắp ráp hoặc máy mua không kèm Windows).' })
}
New-LicenseButton 'Xem key Windows đang cài' {
    $k = Get-InstalledWinKey
    Show-KeyDialog 'Key Windows đang cài' $k $(if ($k) { 'Lưu ý: nếu máy kích hoạt bằng bản quyền số (Digital License) hoặc KMS, đây có thể là key chung (generic) của Microsoft chứ không phải key bạn đã mua.' } else { 'Không đọc được key Windows đang cài.' })
}
New-LicenseButton 'Sao lưu thông tin bản quyền' {
    Add-Job @{ Name = 'Sao lưu bản quyền'; Kind = 'LicenseBackup'; OemKey = $(if ($k = Get-OemKey) { $k } else { '(không có)' }); InstalledKey = $(if ($k = Get-InstalledWinKey) { $k } else { '(không đọc được)' }) }
}

# --- Thong tin may ---
function Get-MachineInfo {
    $L = New-Object System.Collections.ArrayList
    function Add-Line($t) { [void]$L.Add($t) }
    function Add-Head($t) { [void]$L.Add(''); [void]$L.Add("■ $t"); [void]$L.Add('-' * 60) }
    $cs = Get-CimInstance Win32_ComputerSystem
    $os = Get-CimInstance Win32_OperatingSystem
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    Add-Line "THÔNG TIN MÁY TÍNH - $(Get-Date -Format 'dd/MM/yyyy HH:mm')"
    Add-Head 'Máy tính'
    Add-Line ("Tên máy        : {0}" -f $env:COMPUTERNAME)
    Add-Line ("Hãng / Model   : {0} {1}" -f $cs.Manufacturer, $cs.Model)
    $bios = Get-CimInstance Win32_BIOS
    Add-Line ("Số serial      : {0}" -f $bios.SerialNumber)
    $bb = Get-CimInstance Win32_BaseBoard
    Add-Line ("Mainboard      : {0} {1}" -f $bb.Manufacturer, $bb.Product)
    Add-Line ("BIOS           : {0} ({1:dd/MM/yyyy})" -f $bios.SMBIOSBIOSVersion, $bios.ReleaseDate)
    Add-Head 'Windows'
    Add-Line ("Phiên bản      : {0} {1} ({2})" -f $os.Caption, $cv.DisplayVersion, $os.OSArchitecture)
    Add-Line ("Build          : {0}.{1}" -f $os.BuildNumber, $cv.UBR)
    Add-Line ("Ngày cài đặt   : {0:dd/MM/yyyy}" -f $os.InstallDate)
    Add-Line ("Khởi động lúc  : {0:dd/MM/yyyy HH:mm}" -f $os.LastBootUpTime)
    try {
        $lic = Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" | Select-Object -First 1
        $st = @{ 0 = 'Chưa kích hoạt'; 1 = 'Đã kích hoạt'; 2 = 'Thời gian gia hạn'; 3 = 'Gia hạn bổ sung'; 4 = 'Không chính hãng'; 5 = 'Thông báo'; 6 = 'Gia hạn mở rộng' }[[int]$lic.LicenseStatus]
        Add-Line ("Bản quyền      : {0} (key đuôi {1})" -f $st, $lic.PartialProductKey)
    } catch { }
    Add-Head 'CPU'
    foreach ($c in Get-CimInstance Win32_Processor) { Add-Line ("{0}" -f $c.Name.Trim()); Add-Line ("Nhân / Luồng   : {0} / {1}   Xung nhịp tối đa: {2:N2} GHz" -f $c.NumberOfCores, $c.NumberOfLogicalProcessors, ($c.MaxClockSpeed / 1000)) }
    Add-Head 'RAM'
    $mods = @(Get-CimInstance Win32_PhysicalMemory)
    $slots = (Get-CimInstance Win32_PhysicalMemoryArray | Measure-Object -Property MemoryDevices -Sum).Sum
    Add-Line ("Tổng dung lượng: {0:N1} GB   (đang dùng {1} / {2} khe)" -f ($cs.TotalPhysicalMemory / 1GB), $mods.Count, $slots)
    foreach ($m in $mods) { Add-Line ("  - {0}: {1:N0} GB, {2} MHz, {3} {4}" -f $m.DeviceLocator, ($m.Capacity / 1GB), $m.ConfiguredClockSpeed, $m.Manufacturer, "$($m.PartNumber)".Trim()) }
    Add-Head 'Card đồ họa'
    foreach ($g in Get-CimInstance Win32_VideoController) { Add-Line ("{0}   (driver {1})" -f $g.Name, $g.DriverVersion); if ($g.CurrentHorizontalResolution) { Add-Line ("  Độ phân giải: {0} x {1} @ {2} Hz" -f $g.CurrentHorizontalResolution, $g.CurrentVerticalResolution, $g.CurrentRefreshRate) } }
    Add-Head 'Ổ cứng'
    try { foreach ($d in Get-PhysicalDisk) { Add-Line ("{0}   {1:N0} GB   {2} / {3}   Tình trạng: {4}" -f $d.FriendlyName, ($d.Size / 1GB), $d.MediaType, $d.BusType, $d.HealthStatus) } } catch { }
    foreach ($v in Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3') { Add-Line ("  Ổ {0}  trống {1:N1} / {2:N1} GB  ({3})" -f $v.DeviceID, ($v.FreeSpace / 1GB), ($v.Size / 1GB), $v.FileSystem) }
    Add-Head 'Mạng'
    try {
        foreach ($n in Get-NetIPConfiguration -ErrorAction Stop | Where-Object { $_.IPv4Address }) {
            $ad = Get-NetAdapter -InterfaceIndex $n.InterfaceIndex -ErrorAction SilentlyContinue
            Add-Line ("{0}: IP {1}   Gateway {2}   MAC {3}" -f $n.InterfaceAlias, ($n.IPv4Address.IPAddress -join ', '), ($n.IPv4DefaultGateway.NextHop -join ', '), $ad.MacAddress)
        }
    } catch { }
    return ($L -join "`r`n")
}
function Show-TextDialog($title, $text, $fileName) {
    $dlg = New-Object Windows.Forms.Form
    $dlg.Text = $title
    $dlg.ClientSize = New-Object Drawing.Size(820, 620)
    $dlg.StartPosition = 'CenterParent'
    $dlg.Font = $fontUI; $dlg.BackColor = 'White'; $dlg.MinimizeBox = $false
    $tb = New-Object Windows.Forms.TextBox
    $tb.Multiline = $true; $tb.ReadOnly = $true; $tb.ScrollBars = 'Both'; $tb.WordWrap = $false
    $tb.Dock = 'Fill'; $tb.BorderStyle = 'None'; $tb.BackColor = 'White'
    $tb.Font = New-Object Drawing.Font('Consolas', 10)
    $tb.Text = $text
    $pad = New-Object Windows.Forms.Panel
    $pad.Dock = 'Fill'; $pad.Padding = New-Object Windows.Forms.Padding(14, 12, 6, 6)
    $pad.Controls.Add($tb)
    $bar = New-Object Windows.Forms.FlowLayoutPanel
    $bar.Dock = 'Bottom'; $bar.Height = 50; $bar.FlowDirection = 'RightToLeft'
    $bar.Padding = New-Object Windows.Forms.Padding(0, 8, 12, 0)
    $bClose = New-ToolButton 'Đóng' $null $null; $bClose.Add_Click({ $dlg.Close() })
    $bSave = New-ToolButton 'Lưu ra Desktop' $null $null
    $bSave.Add_Click({
        $p = Join-Path ([Environment]::GetFolderPath('Desktop')) $fileName
        [IO.File]::WriteAllText($p, $tb.Text, (New-Object Text.UTF8Encoding($true)))
        [void][Windows.Forms.MessageBox]::Show("Đã lưu: $p", $title, 'OK', 'Information')
    })
    $bCopy = New-ToolButton 'Sao chép' $null $null
    $bCopy.Add_Click({ [Windows.Forms.Clipboard]::SetText($tb.Text); $this.Text = 'Đã sao chép ✓' })
    $bar.Controls.AddRange(@($bClose, $bSave, $bCopy))
    $dlg.Controls.Add($pad); $dlg.Controls.Add($bar)
    $tb.Select(0, 0)
    [void]$dlg.ShowDialog($form)
}

Add-Section $flowS 'Thông tin & dọn dẹp máy'
New-LicenseButton 'Thông tin máy tính' {
    # Thu thap o luong nen (mat vai giay) de giao dien khong bi treo
    Add-Job @{ Name = 'Thu thập thông tin máy'; Kind = 'MachineInfo'; Script = ${function:Get-MachineInfo}.ToString() }
}
New-LicenseButton 'Dọn dẹp nhanh' {
    $r = [Windows.Forms.MessageBox]::Show("Dọn dẹp nhanh sẽ xóa:`n  - File tạm của người dùng và của Windows`n  - Bộ nhớ đệm Windows Update và Delivery Optimization`n  - Báo cáo lỗi Windows`n  - LÀM TRỐNG THÙNG RÁC (không khôi phục lại được)`n`nTiếp tục?", 'Dọn dẹp nhanh', 'YesNo', 'Question')
    if ($r -eq 'Yes') { Add-Job @{ Name = 'Dọn dẹp nhanh'; Kind = 'Cleanup' } }
}

Add-Section $flowS 'Công cụ sửa lỗi Windows'
foreach ($t in $fixTools) {
    $color = $slate
    if ($t.Confirm) { $color = $orange }
    $b = New-ToolButton $t.Text $color $t
    $b.Add_Click({ Invoke-Tool $this.Tag })
    $flowS.Controls.Add($b)
}
$tabSystem.Controls.Add($flowS)

# --- Tab Mang & Networks ---
$tabNet = New-Object Windows.Forms.TabPage; $tabNet.Text = 'Mạng & Networks'
$flowN = New-Flow
function New-NetButton($text, [scriptblock]$onClick) {
    $b = New-ToolButton $text $blue $null
    $b.Add_Click($onClick)
    $flowN.Controls.Add($b)
}

Add-Section $flowN 'Thông tin & kiểm tra'
New-NetButton 'Xem địa chỉ IP của máy' { Add-Job @{ Name = 'Xem địa chỉ IP'; Kind = 'IpInfo' } }
New-NetButton 'Kiểm tra kết nối Internet' { Add-Job @{ Name = 'Kiểm tra Internet'; Kind = 'NetTest' } }
New-NetButton 'Xem mật khẩu Wi-Fi đã lưu' { Add-Job @{ Name = 'Mật khẩu Wi-Fi'; Kind = 'WifiPass' } }
New-NetButton 'Kết nối mạng (ncpa.cpl)' { Invoke-Tool @{ Text = 'Network Connections'; File = 'ncpa.cpl' } }
New-NetButton 'Cài đặt Mạng & Internet' { Invoke-Tool @{ Text = 'Cài đặt Mạng & Internet'; File = 'ms-settings:network' } }

Add-Section $flowN 'DNS'
New-NetButton 'Xóa bộ nhớ đệm DNS' { Add-Job @{ Name = 'Xóa cache DNS'; Kind = 'FlushDns' } }
New-NetButton 'Đổi DNS Google' { Add-Job @{ Name = 'Đổi DNS'; Kind = 'SetDns'; Servers = @('8.8.8.8', '8.8.4.4'); Label = 'Google (8.8.8.8)' } }
New-NetButton 'Đổi DNS Cloudflare' { Add-Job @{ Name = 'Đổi DNS'; Kind = 'SetDns'; Servers = @('1.1.1.1', '1.0.0.1'); Label = 'Cloudflare (1.1.1.1)' } }
New-NetButton 'DNS tự động (mặc định)' { Add-Job @{ Name = 'Đổi DNS'; Kind = 'SetDns'; Servers = $null; Label = 'Tự động' } }

Add-Section $flowN 'File hosts'
New-NetButton 'Khôi phục file hosts mặc định' {
    $r = [Windows.Forms.MessageBox]::Show("Toàn bộ nội dung file hosts sẽ được thay bằng nội dung mặc định của Windows.`nFile cũ sẽ được sao lưu cạnh file hosts (hosts.bak_...).`n`nLưu ý: phần mềm diệt virus có thể chặn thao tác này.`n`nTiếp tục?", 'Khôi phục file hosts', 'YesNo', 'Warning')
    if ($r -eq 'Yes') { Add-Job @{ Name = 'Khôi phục file hosts'; Kind = 'HostsReset' } }
}
New-NetButton 'Mở thư mục chứa file hosts' { Invoke-Tool @{ Text = 'Thư mục file hosts'; File = 'explorer.exe'; Args = "/select,`"$env:windir\System32\drivers\etc\hosts`"" } }
New-NetButton 'Cách làm thủ công' { Invoke-Tool @{ Text = 'Hướng dẫn khôi phục file hosts thủ công'; File = 'https://blogchiasekienthuc.com/thu-thuat-may-tinh/khoi-phuc-file-hosts-tren-windows-ve-mac-dinh.html' } }

Add-Section $flowN 'Sửa lỗi mạng'
New-NetButton 'Đặt lại cấu hình mạng' {
    Invoke-Tool @{ Text = 'Đặt lại cấu hình mạng'; File = 'cmd.exe'; Args = '/k title Reset mang & netsh winsock reset & netsh int ip reset & ipconfig /flushdns & echo. & echo Hay khoi dong lai may tinh.'; Confirm = 'Đặt lại Winsock, TCP/IP và DNS về mặc định (sẽ tạo điểm khôi phục trước, cần khởi động lại máy). Tiếp tục?'; RestorePoint = $true }
}
New-NetButton 'Khôi phục Firewall mặc định' {
    Invoke-Tool @{ Text = 'Khôi phục Firewall mặc định'; File = 'cmd.exe'; Args = '/k title Khoi phuc Firewall & netsh advfirewall reset & netsh advfirewall set allprofiles state on & echo. & echo Da khoi phuc Windows Firewall ve mac dinh.'; Confirm = "Khôi phục Windows Firewall về cấu hình mặc định:`n- Xóa TẤT CẢ quy tắc tường lửa do bạn hoặc phần mềm tự thêm`n- Bật lại tường lửa cho mọi loại mạng`n`nMột số phần mềm (game, chia sẻ máy in, phần mềm điều khiển từ xa...) có thể hỏi lại quyền truy cập mạng.`n`nCông cụ sẽ tạo điểm khôi phục trước. Tiếp tục?"; RestorePoint = $true }
}
New-NetButton 'Tường lửa Windows' { Invoke-Tool @{ Text = 'Windows Firewall'; File = 'firewall.cpl' } }
New-NetButton 'Trạng thái mạng' { Invoke-Tool @{ Text = 'Trạng thái mạng'; File = 'ms-settings:network-status' } }
$tabNet.Controls.Add($flowN)

# --- Tab Gioi thieu ---
$tabAbout = New-Object Windows.Forms.TabPage; $tabAbout.Text = 'Giới thiệu'
$flowA = New-Flow
$navy = [Drawing.ColorTranslator]::FromHtml('#1f2640')
$muted = [Drawing.Color]::FromArgb(71, 85, 105)

# Khoi tieu de: logo + ten + phien ban
$hero = New-Object Windows.Forms.Panel
$hero.Size = New-Object Drawing.Size(1120, 92)
$hero.Margin = New-Object Windows.Forms.Padding(6, 6, 6, 4)
$heroLogo = New-Object Windows.Forms.PictureBox
$heroLogo.Image = $logoSrc; $heroLogo.SizeMode = 'Zoom'
$heroLogo.Size = New-Object Drawing.Size(72, 72); $heroLogo.Location = New-Object Drawing.Point(0, 8)
$heroTitle = New-Object Windows.Forms.Label
$heroTitle.Text = 'Bộ Công Cụ Windows'
$heroTitle.Font = New-Object Drawing.Font('Segoe UI Semibold', 18)
$heroTitle.ForeColor = $navy; $heroTitle.AutoSize = $true
$heroTitle.Location = New-Object Drawing.Point(88, 8)
$heroSub = New-Object Windows.Forms.Label
$heroSub.Text = "Phiên bản $AppVersion  •  Phát triển bởi Blog Chia Sẻ Kiến Thức  •  Dành cho Windows 10 / 11"
$heroSub.Font = New-Object Drawing.Font('Segoe UI', 10)
$heroSub.ForeColor = $muted; $heroSub.AutoSize = $true
$heroSub.Location = New-Object Drawing.Point(91, 50)
$hero.Controls.AddRange(@($heroLogo, $heroTitle, $heroSub))
$flowA.Controls.Add($hero)
$flowA.SetFlowBreak($hero, $true)

function New-InfoCard($icon, $title, $desc, $accent) {
    $card = New-Object Windows.Forms.Panel
    $card.Width = 548
    $card.Margin = New-Object Windows.Forms.Padding(6)
    $card.BackColor = [Drawing.Color]::FromArgb(248, 250, 252)
    $bar = New-Object Windows.Forms.Panel
    $bar.Dock = 'Left'; $bar.Width = 5; $bar.BackColor = $accent
    $ic = New-Object Windows.Forms.Label
    $ic.Text = $icon; $ic.Font = New-Object Drawing.Font('Segoe UI Emoji', 18)
    $ic.ForeColor = $accent; $ic.AutoSize = $false
    $ic.Size = New-Object Drawing.Size(48, 44); $ic.Location = New-Object Drawing.Point(14, 12)
    $ic.TextAlign = 'MiddleCenter'
    $tl = New-Object Windows.Forms.Label
    $tl.Text = $title; $tl.Font = New-Object Drawing.Font('Segoe UI Semibold', 11.5)
    $tl.ForeColor = $navy; $tl.AutoSize = $true; $tl.UseMnemonic = $false
    $tl.Location = New-Object Drawing.Point(70, 12)
    $dl = New-Object Windows.Forms.Label
    $dl.Text = $desc; $dl.Font = New-Object Drawing.Font('Segoe UI', 9.5)
    $dl.ForeColor = $muted; $dl.AutoSize = $true; $dl.UseMnemonic = $false
    $dl.MaximumSize = New-Object Drawing.Size(462, 0)
    $dl.Location = New-Object Drawing.Point(71, 40)
    $card.Controls.AddRange(@($bar, $ic, $tl, $dl))
    $card.Height = [Math]::Max(84, 40 + $dl.PreferredHeight + 14)
    return $card
}
function Add-CardRow($cards) {
    # Hai the tren mot hang, cung chieu cao
    $h = ($cards | Measure-Object -Property Height -Maximum).Maximum
    foreach ($c in $cards) { $c.Height = $h; $flowA.Controls.Add($c) }
    $flowA.SetFlowBreak($cards[-1], $true)
}

$green  = [Drawing.Color]::FromArgb(22, 163, 74)
$purple = [Drawing.Color]::FromArgb(124, 58, 237)
$teal   = [Drawing.Color]::FromArgb(13, 148, 136)
$amber  = [Drawing.Color]::FromArgb(217, 119, 6)

Add-Section $flowA 'Điểm nổi bật'
Add-CardRow @(
    (New-InfoCard '🔗' 'Link tải trực tiếp từ hãng' 'Phần mềm được tải thẳng từ máy chủ chính thức của nhà phát triển (Microsoft, Google, Mozilla, Telegram...). Chữ ký số của hãng được kiểm tra trước khi cài - file bị sửa đổi sẽ bị chặn.' $green),
    (New-InfoCard '⚡' 'Mở công cụ Windows nhanh hơn' 'Gom hàng chục công cụ nằm sâu trong Windows (Regedit, Services, SFC, DISM, Firewall, file hosts...) về một chỗ, chỉ cần 1 cú click. Gõ Ctrl+F để tìm nhanh bất kỳ tính năng nào.' $blue)
)
Add-CardRow @(
    (New-InfoCard '🎁' 'Miễn phí 100%' 'Không thu phí, không quảng cáo, không yêu cầu đăng ký tài khoản. Bạn có thể sử dụng và chia sẻ cho bạn bè, đồng nghiệp hoàn toàn miễn phí.' $purple),
    (New-InfoCard '🛡' 'Minh bạch & an toàn' 'Mã nguồn PowerShell minh bạch, có thể xem toàn bộ bằng Notepad. Bản mới tự cập nhật và được kiểm tra mã SHA-256.Công cụ không thu thập thông tin cá nhân; chỉ kết nối Internet khi tải phần mềm từ hãng hoặc khi bạn xem IP Public.' $teal)
)
Add-CardRow @(
    (New-InfoCard '✋' 'Hỏi trước khi làm' 'Mọi thao tác quan trọng (gỡ phần mềm, xóa key, đặt lại mạng, dọn dẹp...) đều hỏi xác nhận trước. File hosts được sao lưu trước khi sửa.' $amber),
    (New-InfoCard '🪶' 'Nhẹ, không cần cài đặt' 'Không cần cài thêm thư viện hay phần mềm nào. Chỉ 1 file exe portable - chép vào USB là mang đi chạy được ngay trên mọi máy Windows 10/11.' $red)
)

Add-Section $flowA 'Mẹo sử dụng'
$tips = New-Object Windows.Forms.Label
$tips.Text = "•  Nhấn Ctrl+F (hoặc click ô tìm kiếm phía trên) rồi gõ không dấu, ví dụ: ""go office"", ""dia chi ip"", ""hosts"".`n" +
             "•  Có thể bấm nhiều nút cài đặt liên tiếp - các tác vụ sẽ được xếp hàng và chạy lần lượt, theo dõi ở khung nhật ký bên dưới.`n" +
             "•  Tích ""Khởi động cùng Windows"" ở góc dưới bên phải để công cụ tự mở mỗi khi bật máy.`n" +
             "•  Gặp lỗi? Xem nhật ký bên dưới - mỗi bước đều được ghi lại chi tiết."
$tips.Font = New-Object Drawing.Font('Segoe UI', 10)
$tips.ForeColor = $muted; $tips.AutoSize = $true; $tips.UseMnemonic = $false
$tips.MaximumSize = New-Object Drawing.Size(1110, 0)
$tips.Margin = New-Object Windows.Forms.Padding(8, 4, 6, 4)
$flowA.Controls.Add($tips)

Add-Section $flowA 'Liên kết'
foreach ($lk in @(
        @{ Text = 'Truy cập Blog Chia Sẻ Kiến Thức'; File = 'https://blogchiasekienthuc.com/' },
        @{ Text = 'Bài viết giới thiệu công cụ'; File = $ToolPageUrl }
    )) {
    $b = New-ToolButton $lk.Text $purple $lk
    $b.Add_Click({ Invoke-Tool $this.Tag })
    $flowA.Controls.Add($b)
}
$bUpd = New-ToolButton 'Kiểm tra cập nhật' $purple $null
$bUpd.Add_Click({ Add-Job @{ Name = 'Kiểm tra cập nhật'; Kind = 'UpdateCheck'; Url = $UpdateUrl; Current = $AppVersion; Silent = $false } })
$flowA.Controls.Add($bUpd)

$updRegKey = 'HKCU:\Software\BoCongCuWindows'
function Show-UpdateDialog($info, [bool]$silent) {
    $ver = [string]$info.version
    if ($silent) {
        # Lan kiem tra tu dong: khong nhac lai phien ban nguoi dung da chon bo qua
        $skip = (Get-ItemProperty -Path $updRegKey -Name SkipVersion -ErrorAction SilentlyContinue).SkipVersion
        if ($skip -eq $ver) { return }
    }
    $notes = ''
    if ($info.notes) { $notes = "`n`nCó gì mới:`n" + ((@($info.notes) | ForEach-Object { "  • $_" }) -join "`n") }
    $date = ''
    if ($info.date) { $date = " (phát hành $($info.date))" }
    # Tu cap nhat chi khi: dang chay ban .exe + version.json co link exe (https) va ma SHA-256
    $canAuto = $LauncherExe -and ([string]$info.exe -match '^https://') -and ([string]$info.sha256 -match '^[0-9A-Fa-f]{64}$')
    if ($canAuto) { $ask = 'Cập nhật ngay? Công cụ sẽ tự tải, kiểm tra và khởi động lại (khoảng 1 phút).' }
    else { $ask = 'Tải phiên bản mới ngay?' }
    $msg = "Đã có phiên bản mới: $ver$date`nBạn đang dùng: $AppVersion$notes`n`n$ask"
    if ($silent) { $msg += "`n`n(Chọn No để không nhắc lại phiên bản này khi mở công cụ.)" }
    $r = [Windows.Forms.MessageBox]::Show($form, $msg, 'Cập nhật Bộ Công Cụ Windows', 'YesNo', 'Information')
    if ($r -eq 'Yes') {
        $dl = [string]$info.download
        if ($dl -notmatch '^https?://') { $dl = $ToolPageUrl }
        if ($canAuto) {
            Add-Job @{ Name = "Cập nhật lên $ver"; Kind = 'SelfUpdate'; Url = [string]$info.exe; Sha256 = [string]$info.sha256; Version = $ver; Target = $LauncherExe; Page = $dl }
        } else {
            Open-UrlUI $dl "trang tải phiên bản $ver"
        }
    } elseif ($silent) {
        try {
            if (-not (Test-Path $updRegKey)) { New-Item -Path $updRegKey -Force | Out-Null }
            Set-ItemProperty -Path $updRegKey -Name SkipVersion -Value $ver
        } catch { }
    }
}

$foot = New-Object Windows.Forms.Label
$foot.Text = "© $((Get-Date).Year) Blog Chia Sẻ Kiến Thức. Tên và thương hiệu các phần mềm trong công cụ thuộc về nhà phát triển tương ứng.`nCông cụ được cung cấp nguyên trạng - hãy sao lưu dữ liệu quan trọng trước khi thực hiện các thao tác hệ thống."
$foot.Font = New-Object Drawing.Font('Segoe UI', 9)
$foot.ForeColor = [Drawing.Color]::FromArgb(148, 163, 184)
$foot.AutoSize = $true; $foot.MaximumSize = New-Object Drawing.Size(1110, 0)
$foot.Margin = New-Object Windows.Forms.Padding(8, 18, 6, 4)
$flowA.SetFlowBreak($flowA.Controls[$flowA.Controls.Count - 1], $true)
$flowA.Controls.Add($foot)
$tabAbout.Controls.Add($flowA)

$tabs.TabPages.AddRange(@($tabInstall, $tabUninstall, $tabSystem, $tabNet, $tabAbout))

# Khoang trang cuoi moi tab: FlowLayoutPanel bo qua Padding duoi khi cuon,
# nen them 1 khoi trong de hang nut cuoi khong bi sat/cat mep
foreach ($pg in $tabs.TabPages) {
    $fl = $pg.Controls[0]
    if ($fl.Controls.Count -gt 0) { $fl.SetFlowBreak($fl.Controls[$fl.Controls.Count - 1], $true) }
    $sp = New-Object Windows.Forms.Panel
    $sp.Size = New-Object Drawing.Size(10, 30)
    $sp.Margin = New-Object Windows.Forms.Padding(0)
    $fl.Controls.Add($sp)
}

# (5) Chu thich cho cac nut con lai (nut cai dat da co chu thich rieng)
$tipMap = @{
    'Chọn nhiều phần mềm'                 = 'Bật chế độ chọn nhiều: bấm vào các nút phần mềm để đánh dấu, rồi cài tất cả một lượt.'
    'Chọn các mục chưa cài'               = 'Tự đánh dấu mọi phần mềm chưa có trên máy (trừ Office).'
    'Bỏ chọn tất cả'                      = 'Bỏ đánh dấu tất cả phần mềm đã chọn.'
    'Gỡ cài đặt phần mềm'                 = 'Mở Programs and Features (appwiz.cpl) - danh sách phần mềm để gỡ.'
    'Ứng dụng đã cài (Settings)'          = 'Mở Cài đặt > Ứng dụng, gỡ được cả ứng dụng Microsoft Store.'
    'Bật/tắt tính năng Windows'           = 'Bật/tắt .NET Framework, Hyper-V, WSL, Sandbox, SMB 1.0...'
    'Ứng dụng khởi động'                  = 'Chọn phần mềm nào được tự chạy khi bật máy - giúp máy khởi động nhanh hơn.'
    'Gỡ sạch Autodesk'                    = 'Gỡ toàn bộ AutoCAD, Revit, 3ds Max... và dọn sạch dịch vụ, Registry, file bản quyền, tường lửa, hosts. Tự tạo điểm khôi phục trước.'
    'Công cụ sửa lỗi gỡ cài đặt (Microsoft)' = 'Công cụ của Microsoft gỡ các phần mềm bị kẹt, không gỡ được theo cách thông thường.'
    'Xem hướng dẫn chi tiết'              = 'Mở bài hướng dẫn trên Blog Chia Sẻ Kiến Thức.'
    'Gỡ chưa sạch? Xem gợi ý'             = '11 cách xử lý khi gỡ Autodesk chưa sạch hoặc cài lại bị lỗi.'
    'Gỡ sạch Office - Cách 1'             = 'Gỡ toàn bộ Office 2013-2024 / Microsoft 365 bằng công cụ chính thức của Microsoft. Tự tạo điểm khôi phục trước.'
    'Gỡ sạch Office - Cách 2 (Microsoft)' = 'Mở công cụ gỡ Office của Microsoft (ứng dụng Get Help) - gỡ được cả Office 2010/2013 bản cũ.'
    'Đặt lại giờ hệ thống'                = 'Đồng bộ giờ với máy chủ thời gian Internet. Giờ sai gây lỗi web HTTPS, lỗi bản quyền phần mềm.'
    'Thay đổi hình nền'                   = 'Chọn một ảnh trong máy để làm hình nền Desktop.'
    'Khôi phục hình nền mặc định'         = 'Đặt lại hình nền gốc của Windows.'
    'Mở hộp thoại Run'                    = 'Mở hộp thoại Run (giống phím Windows + R).'
    'Mở Regedit'                          = 'Mở Registry Editor - chỉ sửa khi bạn biết rõ mình đang làm gì.'
    'Cài đặt icon Desktop'                = 'Hiện/ẩn icon This PC, Recycle Bin, Network, Control Panel trên Desktop.'
    'Mở Control Panel'                    = 'Mở Control Panel cổ điển của Windows.'
    'Xem thông tin key Windows'           = 'Xem phiên bản Windows, 5 ký tự cuối của key và trạng thái kích hoạt.'
    'Xóa key Windows - Cách 1'            = 'Gỡ key Windows (slmgr /upk, /cpky, /rearm) để nhập key mới. Tự tạo điểm khôi phục trước.'
    'Xóa key Windows - Cách 2 (KMS)'      = 'Dành cho máy từng dùng KMSAuto/KMSpico: gỡ key, xóa máy chủ KMS và tàn dư công cụ kích hoạt lậu.'
    'Nhập key Windows mới'                = 'Nhập key bản quyền Windows và kích hoạt online.'
    'Mở trang Kích hoạt Windows'          = 'Mở Cài đặt > Kích hoạt của Windows.'
    'Hướng dẫn xóa key Windows'           = 'Mở bài hướng dẫn xóa key Windows trên blog.'
    'Xem thông tin key Office'            = 'Xem thông tin bản quyền Office (OSPP.VBS /dstatus).'
    'Xóa key Office - Cách 1'             = 'Tự tìm và gỡ tất cả key Office đang cài. Tự tạo điểm khôi phục trước.'
    'Xóa key Office - Cách 2 (sạch)'      = 'Gỡ key, xóa KMS, xóa giấy phép lưu tạm và đăng xuất tài khoản Office. Đóng Word/Excel trước khi chạy.'
    'Nhập key Office mới'                 = 'Nhập key bản quyền Office và kích hoạt online.'
    'Hướng dẫn xóa key Office'            = 'Mở bài hướng dẫn xóa key Office trên blog.'
    'Xem key Windows gốc (BIOS)'          = 'Đọc key Windows bản quyền do hãng máy (Dell, HP, Lenovo...) gắn sẵn trong BIOS.'
    'Xem key Windows đang cài'            = 'Đọc đầy đủ 25 ký tự key Windows đang cài trong Registry.'
    'Sao lưu thông tin bản quyền'         = 'Lưu key và thông tin kích hoạt Windows/Office ra file trên Desktop.'
    'Thông tin máy tính'                  = 'Xem cấu hình: CPU, RAM, ổ cứng, card đồ họa, mainboard, phiên bản Windows... và sao chép/lưu ra file.'
    'Dọn dẹp nhanh'                       = 'Xóa file tạm, bộ nhớ đệm Windows Update, báo cáo lỗi và làm trống Thùng rác.'
    'Quét & sửa file hệ thống (SFC)'      = 'sfc /scannow: quét và sửa các file hệ thống Windows bị hỏng (10-30 phút).'
    'Sửa ảnh Windows (DISM)'              = 'DISM /RestoreHealth: sửa kho thành phần Windows - chạy khi SFC báo không sửa được.'
    'Kiểm tra ổ đĩa C: (CHKDSK)'          = 'Lên lịch kiểm tra và sửa lỗi ổ C: ở lần khởi động lại tiếp theo.'
    'Sửa lỗi Windows Update'              = 'Làm mới bộ nhớ đệm Windows Update khi cập nhật bị treo hoặc báo lỗi. Tự tạo điểm khôi phục trước.'
    'Tạo điểm khôi phục'                  = 'Tạo ngay một điểm khôi phục hệ thống để quay lại khi có sự cố.'
    'Trình khắc phục sự cố'               = 'Mở các trình khắc phục sự cố có sẵn của Windows.'
    'Dọn dẹp ổ đĩa'                       = 'Mở Disk Cleanup (cleanmgr) của Windows.'
    'Chẩn đoán bộ nhớ RAM'                = 'Kiểm tra lỗi RAM (máy sẽ khởi động lại để kiểm tra).'
    'Khôi phục hệ thống'                  = 'Đưa Windows về một điểm khôi phục trước đó.'
    'Trình quản lý thiết bị'              = 'Xem, cập nhật, gỡ driver phần cứng.'
    'Dịch vụ (Services)'                  = 'Bật/tắt, khởi động lại các dịch vụ Windows.'
    'Cấu hình khởi động'                  = 'msconfig: chế độ khởi động, Safe Mode, dịch vụ khởi động.'
    'Trình xem sự kiện'                   = 'Event Viewer: xem nhật ký lỗi của Windows.'
    'Task Manager'                        = 'Xem và tắt các chương trình đang chạy.'
    'Xem địa chỉ IP của máy'              = 'Xem IP Public, IP nội bộ, Gateway, DNS, địa chỉ MAC của từng card mạng.'
    'Kiểm tra kết nối Internet'           = 'Kiểm tra lần lượt modem → Internet → DNS → web để biết mạng lỗi ở đâu.'
    'Xem mật khẩu Wi-Fi đã lưu'           = 'Liệt kê tên và mật khẩu các mạng Wi-Fi máy từng kết nối.'
    'Kết nối mạng (ncpa.cpl)'             = 'Mở Network Connections: bật/tắt card mạng, đặt IP tĩnh.'
    'Cài đặt Mạng & Internet'             = 'Mở Cài đặt > Mạng & Internet của Windows.'
    'Xóa bộ nhớ đệm DNS'                  = 'ipconfig /flushdns - sửa lỗi không vào được web sau khi đổi DNS/hosts.'
    'Đổi DNS Google'                      = 'Đặt DNS 8.8.8.8 / 8.8.4.4 cho card mạng đang dùng.'
    'Đổi DNS Cloudflare'                  = 'Đặt DNS 1.1.1.1 / 1.0.0.1 cho card mạng đang dùng.'
    'DNS tự động (mặc định)'              = 'Trả DNS về tự động theo modem/nhà mạng.'
    'Khôi phục file hosts mặc định'       = 'Ghi lại file hosts gốc của Windows (có sao lưu file cũ). Sửa lỗi bị chặn web.'
    'Mở thư mục chứa file hosts'          = 'Mở thư mục C:\Windows\System32\drivers\etc.'
    'Cách làm thủ công'                   = 'Mở bài hướng dẫn khôi phục file hosts về mặc định bằng tay trên blog.'
    'Đặt lại cấu hình mạng'               = 'Reset Winsock, TCP/IP, DNS - sửa lỗi mất mạng, có mạng nhưng không vào được web. Tự tạo điểm khôi phục trước.'
    'Khôi phục Firewall mặc định'         = 'Xóa mọi quy tắc tường lửa tự thêm và bật lại Windows Firewall. Tự tạo điểm khôi phục trước.'
    'Tường lửa Windows'                   = 'Mở cài đặt Windows Defender Firewall.'
    'Trạng thái mạng'                     = 'Mở trang trạng thái mạng, có trình khắc phục sự cố mạng.'
    'Truy cập Blog Chia Sẻ Kiến Thức'     = 'Mở blogchiasekienthuc.com.'
    'Kiểm tra cập nhật'                   = 'Kiểm tra phiên bản mới của Bộ Công Cụ Windows.'
    'Bài viết giới thiệu công cụ'         = 'Mở bài viết giới thiệu, hướng dẫn sử dụng và tải phiên bản mới nhất của công cụ.'
}
foreach ($pg in $tabs.TabPages) {
    foreach ($c in $pg.Controls[0].Controls) {
        if ($c -is [Windows.Forms.Button] -and -not ($script:installButtons -contains $c) -and $tipMap.ContainsKey($c.Text)) { $toolTip.SetToolTip($c, $tipMap[$c.Text]) }
    }
}

# --- Khu vuc nhat ky + tien trinh ---
$bottom = New-Object Windows.Forms.Panel
$bottom.Dock = 'Bottom'; $bottom.Height = 160
$bottom.Padding = New-Object Windows.Forms.Padding(10, 6, 10, 10)

$status = New-Object Windows.Forms.Label
$status.Dock = 'Fill'
$status.TextAlign = 'MiddleLeft'
$status.Text = 'Sẵn sàng.'

# --- Khoi dong cung Windows (Task Scheduler, chay voi quyen cao nhat => khong hien hop thoai UAC moi lan khoi dong) ---
$startupTaskName = 'BoCongCuWindows'
function Get-StartupTask { Get-ScheduledTask -TaskName $startupTaskName -TaskPath '\' -ErrorAction SilentlyContinue }
function Get-StartupCommand {
    # Ban .exe: chay thang file exe; ban script: chay qua powershell.exe
    if ($LauncherExe) { return @{ Exe = $LauncherExe; Args = '' } }
    return @{ Exe = 'powershell.exe'; Args = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$PSCommandPath`"" }
}
function Register-StartupTask {
    $cmd = Get-StartupCommand
    if ($cmd.Args) { $action = New-ScheduledTaskAction -Execute $cmd.Exe -Argument $cmd.Args }
    else { $action = New-ScheduledTaskAction -Execute $cmd.Exe }
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $trigger.Delay = 'PT10S'
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $startupTaskName -TaskPath '\' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description 'Khởi động Bộ Công Cụ Windows cùng Windows (blogchiasekienthuc.com)' -Force -ErrorAction Stop | Out-Null
}

$chkStartup = New-Object Windows.Forms.CheckBox
$chkStartup.Text = 'Khởi động cùng Windows'
$chkStartup.AutoSize = $true
$chkStartup.Dock = 'Right'
$chkStartup.Cursor = 'Hand'
$existingTask = Get-StartupTask
$chkStartup.Checked = [bool]$existingTask
# Neu thu muc cong cu da bi di chuyen, cap nhat lai duong dan trong tac vu
if ($existingTask -and $isAdmin) {
    $want = Get-StartupCommand
    $act = $existingTask.Actions[0]
    if (($act.Execute -ne $want.Exe) -or ("$($act.Arguments)" -ne "$($want.Args)")) { try { Register-StartupTask } catch { } }
}
if (-not $isAdmin) { $chkStartup.Enabled = $false }
$chkStartup.Add_CheckedChanged({
    if ($script:startupBusy) { return }
    $script:startupBusy = $true
    try {
        if ($chkStartup.Checked) {
            Register-StartupTask
            $sync.Log.Enqueue(('[{0:HH:mm:ss}] Đã BẬT khởi động cùng Windows - công cụ sẽ tự mở sau khi đăng nhập (không hỏi quyền Admin).' -f (Get-Date)))
        } else {
            Unregister-ScheduledTask -TaskName $startupTaskName -TaskPath '\' -Confirm:$false -ErrorAction Stop
            $sync.Log.Enqueue(('[{0:HH:mm:ss}] Đã TẮT khởi động cùng Windows.' -f (Get-Date)))
        }
    } catch {
        $sync.Log.Enqueue(('[{0:HH:mm:ss}] Không thay đổi được thiết lập khởi động: {1}' -f (Get-Date), $_.Exception.Message))
        $chkStartup.Checked = -not $chkStartup.Checked
    } finally { $script:startupBusy = $false }
})

$statusRow = New-Object Windows.Forms.Panel
$statusRow.Dock = 'Top'; $statusRow.Height = 26
$statusRow.Controls.Add($status)
$statusRow.Controls.Add($chkStartup)
$progress = New-Object Windows.Forms.ProgressBar
$progress.Dock = 'Top'; $progress.Height = 16

$logBox = New-Object Windows.Forms.TextBox
$logBox.Multiline = $true; $logBox.ReadOnly = $true; $logBox.ScrollBars = 'Vertical'
$logBox.Dock = 'Fill'
$logBox.BackColor = [Drawing.Color]::FromArgb(15, 23, 42)
$logBox.ForeColor = [Drawing.Color]::FromArgb(226, 232, 240)
$logBox.Font = New-Object Drawing.Font('Consolas', 9.5)
$spacer = New-Object Windows.Forms.Panel; $spacer.Dock = 'Top'; $spacer.Height = 6

$bottom.Controls.Add($logBox)
$bottom.Controls.Add($spacer)
$bottom.Controls.Add($progress)
$bottom.Controls.Add($statusRow)

$form.Controls.Add($tabs)
$form.Controls.Add($bottom)
$form.Controls.Add($header)

# ------------------------------------------------------------------
# Tim kiem nhanh tinh nang (goc phai thanh tab)
# ------------------------------------------------------------------
function ConvertTo-Plain([string]$s) {
    # Bo dau tieng Viet de go "go cai dat" van tim ra "Gỡ cài đặt"
    $n = $s.ToLowerInvariant().Replace('đ', 'd').Normalize([Text.NormalizationForm]::FormD)
    $sb = New-Object Text.StringBuilder
    foreach ($ch in $n.ToCharArray()) {
        if ([Globalization.CharUnicodeInfo]::GetUnicodeCategory($ch) -ne 'NonSpacingMark') { [void]$sb.Append($ch) }
    }
    return $sb.ToString()
}

# Danh muc tat ca nut bam: ten nut, tab, nhom
$searchIndex = New-Object System.Collections.ArrayList
for ($ti = 0; $ti -lt $tabs.TabPages.Count; $ti++) {
    $page = $tabs.TabPages[$ti]
    $flow = $page.Controls[0]
    $section = ''
    foreach ($c in $flow.Controls) {
        if ($c -is [Windows.Forms.Label]) { $section = $c.Text }
        elseif ($c -is [Windows.Forms.Button]) {
            [void]$searchIndex.Add([pscustomobject]@{
                Idx = $searchIndex.Count; Text = $c.Text.Replace('&&', '&'); Tab = $ti; TabName = $page.Text; Section = $section; Button = $c; Flow = $flow
                Key = ConvertTo-Plain "$($c.Text) $section $($page.Text)"
                TextKey = ConvertTo-Plain $c.Text.Replace('&&', '&')
            })
        }
    }
}

$searchBox = New-Object Windows.Forms.TextBox
$searchBox.Font = New-Object Drawing.Font('Segoe UI', 10.5)
$searchBox.BorderStyle = 'None'
# Khung vien chua o nhap + nut X
$searchWrap = New-Object Windows.Forms.Panel
$searchWrap.BorderStyle = 'FixedSingle'
$searchWrap.BackColor = 'White'
$searchWrap.Anchor = 'Top, Right'
$searchWrap.Size = New-Object Drawing.Size(300, ($searchBox.PreferredHeight + 6))
$searchWrap.Padding = New-Object Windows.Forms.Padding(6, 3, 0, 0)
$searchBox.Dock = 'Fill'
$searchWrap.Controls.Add($searchBox)
$form.Controls.Add($searchWrap)
$searchWrap.BringToFront()
$searchWrap.Add_Click({ $searchBox.Focus() })
try { [void][Native.Wall]::SendMessage($searchBox.Handle, 0x1501, [IntPtr]1, 'Tìm nhanh tính năng (gõ từ 2 ký tự)...') } catch { }

# Nut X xoa nhanh noi dung tim kiem (chi hien khi co chu)
$searchClear = New-Object Windows.Forms.Label
$searchClear.Text = '✕'
$searchClear.Font = New-Object Drawing.Font('Segoe UI', 9.5)
$searchClear.ForeColor = [Drawing.Color]::FromArgb(120, 120, 120)
$searchClear.BackColor = $searchBox.BackColor
$searchClear.TextAlign = 'MiddleCenter'
$searchClear.Dock = 'Right'
$searchClear.Width = 24
$searchClear.Cursor = 'Hand'
$searchClear.Visible = $false
$searchClear.Margin = New-Object Windows.Forms.Padding(0)
$searchWrap.Controls.Add($searchClear)
$searchClear.BringToFront()
# Dock Fill (o nhap) phai xep sau Dock Right (nut X) de khong de len nhau
$searchBox.BringToFront()
$searchClear.Add_MouseEnter({ $searchClear.ForeColor = [Drawing.Color]::FromArgb(220, 38, 38) })
$searchClear.Add_MouseLeave({ $searchClear.ForeColor = [Drawing.Color]::FromArgb(120, 120, 120) })
$searchClear.Add_Click({ $searchBox.Clear(); $searchList.Visible = $false; $searchBox.Focus() })
$searchBox.Add_TextChanged({ $searchClear.Visible = ($searchBox.TextLength -gt 0) })

$searchList = New-Object Windows.Forms.ListBox
$searchList.Font = New-Object Drawing.Font('Segoe UI', 10)
$searchList.Width = 420
$searchList.IntegralHeight = $false
$searchList.Visible = $false
$searchList.Anchor = 'Top, Right'
$searchList.BorderStyle = 'FixedSingle'
$form.Controls.Add($searchList)
$searchList.BringToFront()

function Set-SearchPosition {
    $x = $form.ClientSize.Width - $searchWrap.Width - 14
    $y = $header.Height + [int](($tabs.ItemSize.Height - $searchWrap.Height) / 2) + 2
    $searchWrap.Location = New-Object Drawing.Point($x, $y)
    # Danh sach goi y rong hon o tim kiem, can le phai
    $searchList.Location = New-Object Drawing.Point(($x + $searchWrap.Width - $searchList.Width), ($y + $searchWrap.Height - 1))
}
Set-SearchPosition
$form.Add_Resize({ Set-SearchPosition })

$script:searchHits = @()
function Update-SearchList {
    $q = ConvertTo-Plain $searchBox.Text.Trim()
    $searchList.Items.Clear()
    if ($q.Length -lt 2) { $searchList.Visible = $false; return }
    $words = $q -split '\s+' | Where-Object { $_ }
    $hits = @($searchIndex | Where-Object { $k = $_.Key; -not ($words | Where-Object { $k -notlike "*$_*" }) })
    # Uu tien: ten nut chua ca cum tu > ten nut chua moi tu > chi khop ten nhom/tab
    $script:searchHits = @($hits | Sort-Object -Property @{ Expression = {
        $tk = $_.TextKey
        if ($tk -like "*$q*") { 0 }
        elseif (-not ($words | Where-Object { $tk -notlike "*$_*" })) { 1 }
        else { 2 } } }, Idx)
    if ($script:searchHits.Count -eq 0) {
        [void]$searchList.Items.Add('  Không tìm thấy tính năng phù hợp')
    } else {
        foreach ($h in $script:searchHits) { [void]$searchList.Items.Add(('  {0}   —   {1}' -f $h.Text, $h.TabName)) }
    }
    $searchList.Height = $searchList.ItemHeight * [Math]::Min(10, [Math]::Max(1, $searchList.Items.Count)) + 8
    $searchList.Visible = $true
    $searchList.BringToFront()
}

$script:flashTimer = $null
function Show-SearchHit($hit) {
    if (-not $hit) { return }
    $searchList.Visible = $false
    $tabs.SelectedIndex = $hit.Tab
    $hit.Flow.ScrollControlIntoView($hit.Button)
    $hit.Button.Focus()
    # Nhay mau nut duoc chon de de nhan ra; bam Enter/Space de chay
    $btn = $hit.Button
    $orig = $btn.BackColor
    $btn.BackColor = [Drawing.ColorTranslator]::FromHtml('#f59e0b')
    if ($script:flashTimer) { $script:flashTimer.Stop() }
    $script:flashBtn = $btn; $script:flashOrig = $orig
    $script:flashTimer = New-Object Windows.Forms.Timer
    $script:flashTimer.Interval = 1600
    $script:flashTimer.Add_Tick({ $script:flashTimer.Stop(); $script:flashBtn.BackColor = $script:flashOrig })
    $script:flashTimer.Start()
    $sync.Log.Enqueue(('[{0:HH:mm:ss}] Tìm thấy: "{1}" (tab {2}) - bấm Enter hoặc click để chạy.' -f (Get-Date), $hit.Text, $hit.TabName))
}

$searchBox.Add_TextChanged({ Update-SearchList })
$searchBox.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq 'Down' -and $searchList.Visible -and $script:searchHits.Count -gt 0) {
        $searchList.Focus(); $searchList.SelectedIndex = 0; $e.Handled = $true
    } elseif ($e.KeyCode -eq 'Enter') {
        if ($script:searchHits.Count -gt 0 -and $searchList.Visible) { Show-SearchHit $script:searchHits[0] }
        $e.SuppressKeyPress = $true
    } elseif ($e.KeyCode -eq 'Escape') {
        $searchBox.Clear(); $searchList.Visible = $false; $e.SuppressKeyPress = $true
    }
})
$searchBox.Add_Leave({
    $pt = $searchList.PointToClient([Windows.Forms.Cursor]::Position)
    if (-not ($searchList.Focused -or $searchList.ClientRectangle.Contains($pt))) { $searchList.Visible = $false }
})
$searchBox.Add_Enter({ if ($searchBox.Text.Trim().Length -ge 2) { Update-SearchList } })
$searchList.Add_MouseClick({
    $i = $searchList.IndexFromPoint($_.Location)
    if ($i -ge 0 -and $i -lt $script:searchHits.Count) { Show-SearchHit $script:searchHits[$i] }
})
$searchList.Add_KeyDown({
    param($s, $e)
    if ($e.KeyCode -eq 'Enter' -and $searchList.SelectedIndex -ge 0 -and $searchList.SelectedIndex -lt $script:searchHits.Count) {
        Show-SearchHit $script:searchHits[$searchList.SelectedIndex]; $e.SuppressKeyPress = $true
    } elseif ($e.KeyCode -eq 'Escape') { $searchList.Visible = $false; $searchBox.Focus() }
    elseif ($e.KeyCode -eq 'Up' -and $searchList.SelectedIndex -le 0) { $searchBox.Focus(); $e.Handled = $true }
})
$searchList.Add_Leave({ if (-not $searchBox.Focused) { $searchList.Visible = $false } })
# Ctrl+F de nhay vao o tim kiem
$form.KeyPreview = $true
$form.Add_KeyDown({ param($s, $e) if ($e.Control -and $e.KeyCode -eq 'F') { $searchBox.Focus(); $searchBox.SelectAll(); $e.SuppressKeyPress = $true } })

if (-not $isAdmin) { $sync.Log.Enqueue('[!] Đang chạy KHÔNG có quyền Administrator - một số chức năng sẽ không hoạt động.') }
$sync.Log.Enqueue('Chào bạn! Bấm vào một nút để bắt đầu. Các tác vụ cài đặt sẽ được chạy lần lượt theo thứ tự.')

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 200
$timer.Add_Tick({
    $m = $null
    while ($sync.Log.TryDequeue([ref]$m)) { $logBox.AppendText($m + "`r`n") }
    if ($sync.ShowAdskTips) { $sync.ShowAdskTips = $false; Show-AdskTips }
    if ($sync.ShowInfo) { $sync.ShowInfo = $false; Show-TextDialog $sync.InfoTitle $sync.InfoText $sync.InfoFile }
    if ($sync.ShowUpdate) { $sync.ShowUpdate = $false; Show-UpdateDialog $sync.UpdateInfo $sync.UpdateSilent }
    if ($sync.RestartExe -and -not $sync.Busy) {
        # Ban moi da thay xong -> mo ban moi (thua huong quyen Admin, khong hoi lai UAC) roi dong ban cu
        $newExe = $sync.RestartExe; $sync.RestartExe = $null
        try { Start-Process -FilePath $newExe } catch { }
        $timer.Stop(); $sync.Stop = $true
        $form.Close()
        return
    }
    if ($sync.Ask) {
        $sync.Ask = $false
        $ans = [Windows.Forms.MessageBox]::Show($form, $sync.AskMsg, 'Bộ Công Cụ Windows', 'YesNo', 'Warning', 'Button2')
        $sync.AskResult = [string]$ans
    }
    if ($sync.RefreshInstalled -and -not $sync.Busy) { $sync.RefreshInstalled = $false; Update-InstalledMarks }
    if ($sync.Busy) {
        $p = [int]$sync.Progress
        if ($p -lt 0) {
            if ($progress.Style -ne 'Marquee') { $progress.Style = 'Marquee' }
            $status.Text = "Đang xử lý: $($sync.Current)..."
        } else {
            if ($progress.Style -ne 'Continuous') { $progress.Style = 'Continuous' }
            $progress.Value = [Math]::Min(100, [Math]::Max(0, $p))
            $status.Text = "Đang tải: $($sync.Current) - $p%"
        }
        $q = $sync.Jobs.Count
        if ($q -gt 0) { $status.Text += "   (còn $q tác vụ đang chờ)" }
    } else {
        if ($progress.Style -ne 'Continuous') { $progress.Style = 'Continuous' }
        $progress.Value = 0
        $status.Text = 'Sẵn sàng.'
    }
})
$timer.Start()

$form.Add_FormClosing({
    if ($sync.Busy) {
        $r = [Windows.Forms.MessageBox]::Show("Đang có tác vụ chạy ($($sync.Current)). Vẫn thoát?", 'Thoát', 'YesNo', 'Warning')
        if ($r -ne 'Yes') { $_.Cancel = $true; return }
    }
    $sync.Stop = $true
    $timer.Stop()
})

# Sau khi tu cap nhat, ban cu co the van dang dong khi ban moi khoi dong -> thu xoa file .old lan nua sau 8 giay
if ($LauncherExe -and (Test-Path -LiteralPath "$LauncherExe.old")) {
    $script:oldCleanTimer = New-Object Windows.Forms.Timer
    $script:oldCleanTimer.Interval = 8000
    $script:oldCleanTimer.Add_Tick({ $script:oldCleanTimer.Stop(); Remove-Item -LiteralPath "$LauncherExe.old" -Force -ErrorAction SilentlyContinue })
    $script:oldCleanTimer.Start()
}

# Tu kiem tra cap nhat (am tham) moi khi mo cong cu
$form.Add_Shown({ $sync.Jobs.Enqueue(@{ Name = 'Kiểm tra cập nhật'; Kind = 'UpdateCheck'; Url = $UpdateUrl; Current = $AppVersion; Silent = $true }) })

[void]$form.ShowDialog()
$sync.Stop = $true
try { $ps.Stop(); $ps.Dispose(); $runspace.Close() } catch { }
