<#
    Dong goi Bo Cong Cu Windows thanh 1 file exe portable: dist\BoCongCuWindows.exe
    Cach dung (moi lan sua BoCongCuWindows.ps1 thi chay lai):
        powershell -ExecutionPolicy Bypass -File build\build.ps1
    Chi dung trinh bien dich C# co san trong Windows (.NET Framework 4) - khong can cai them gi.
#>
param(
    [switch]$TestNoAdmin,  # chi de kiem thu: tao ban khong xin quyen Admin vao build\obj\test.exe
    [string]$OutFile,      # chi de kiem thu: duong dan file exe dau ra
    [string]$Version       # chi de kiem thu: ghi de so phien ban
)
$ErrorActionPreference = 'Stop'
$root   = Split-Path -Parent $PSScriptRoot
$here   = $PSScriptRoot
$obj    = Join-Path $here 'obj'
$dist   = Join-Path $root 'dist'
$script = Join-Path $root 'BoCongCuWindows.ps1'
$logo   = Join-Path $root 'logo.png'
New-Item -ItemType Directory -Force -Path $obj, $dist | Out-Null

$csc = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:windir 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw 'Không tìm thấy trình biên dịch C# (.NET Framework 4).' }
# Thu vien PowerShell co san cua Windows (System.Management.Automation.dll trong GAC)
$sma = [System.Management.Automation.PowerShell].Assembly.Location
if (-not $sma -or -not (Test-Path $sma)) { throw 'Không tìm thấy System.Management.Automation.dll - hãy chạy build bằng Windows PowerShell 5.1.' }

# 1. Script phai la UTF-8 co BOM de PowerShell 5.1 doc dung tieng Viet
$text = [IO.File]::ReadAllText($script, [Text.Encoding]::UTF8)
[IO.File]::WriteAllText($script, $text, (New-Object Text.UTF8Encoding($true)))
$errs = $null
[void][Management.Automation.Language.Parser]::ParseFile($script, [ref]$null, [ref]$errs)
if ($errs.Count) { throw "Script có lỗi cú pháp: $($errs[0].Message) (dòng $($errs[0].Extent.StartLineNumber))" }
$ver = [regex]::Match($text, "\`$AppVersion\s*=\s*'([\d\.]+)'").Groups[1].Value
if (-not $ver) { $ver = '1.0.0' }
if ($Version) { $ver = $Version }
$ver4 = (($ver.Split('.') + @('0', '0', '0', '0'))[0..3]) -join '.'
Write-Host "Phiên bản: $ver"

# 2. Icon nhieu kich thuoc (PNG trong ICO) tu logo.png
Add-Type -AssemblyName System.Drawing
$src = [Drawing.Image]::FromFile($logo)
$sizes = 16, 24, 32, 48, 64, 128, 256
$pngs = foreach ($s in $sizes) {
    $bmp = New-Object Drawing.Bitmap($s, $s)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = 'HighQualityBicubic'; $g.SmoothingMode = 'AntiAlias'; $g.PixelOffsetMode = 'HighQuality'
    $g.DrawImage($src, 0, 0, $s, $s); $g.Dispose()
    $ms = New-Object IO.MemoryStream; $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
    , $ms.ToArray()
}
$src.Dispose()
$ico = Join-Path $obj 'app.ico'
$fs = [IO.File]::Create($ico); $bw = New-Object IO.BinaryWriter($fs)
$bw.Write([uint16]0); $bw.Write([uint16]1); $bw.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $s = $sizes[$i]; $wb = if ($s -ge 256) { 0 } else { $s }
    $bw.Write([byte]$wb); $bw.Write([byte]$wb); $bw.Write([byte]0); $bw.Write([byte]0)
    $bw.Write([uint16]1); $bw.Write([uint16]32); $bw.Write([uint32]$pngs[$i].Length); $bw.Write([uint32]$offset)
    $offset += $pngs[$i].Length
}
foreach ($p in $pngs) { $bw.Write($p) }
$bw.Close()

# 3. Thong tin phien ban hien trong Properties > Details cua file exe
$info = @"
using System.Reflection;
[assembly: AssemblyTitle("Bộ Công Cụ Windows")]
[assembly: AssemblyDescription("Bộ Công Cụ Windows - Blog Chia Sẻ Kiến Thức")]
[assembly: AssemblyCompany("Blog Chia Sẻ Kiến Thức")]
[assembly: AssemblyProduct("Bộ Công Cụ Windows")]
[assembly: AssemblyCopyright("© $((Get-Date).Year) Blog Chia Sẻ Kiến Thức - blogchiasekienthuc.com")]
[assembly: AssemblyVersion("$ver4")]
[assembly: AssemblyFileVersion("$ver4")]
[assembly: AssemblyInformationalVersion("$ver")]
"@
[IO.File]::WriteAllText((Join-Path $obj 'AssemblyInfo.cs'), $info, (New-Object Text.UTF8Encoding($true)))

# 4. Manifest: xin quyen Administrator
$level = if ($TestNoAdmin) { 'asInvoker' } else { 'requireAdministrator' }
$man = (Get-Content (Join-Path $here 'app.manifest') -Raw).Replace('__LEVEL__', $level)
[IO.File]::WriteAllText((Join-Path $obj 'app.manifest'), $man, (New-Object Text.UTF8Encoding($false)))

# 5. Bien dich
$out = if ($OutFile) { $OutFile } elseif ($TestNoAdmin) { Join-Path $obj 'test.exe' } else { Join-Path $dist 'BoCongCuWindows.exe' }
$cscArgs = @(
    '/nologo', '/target:winexe', '/platform:anycpu', '/optimize+', '/codepage:65001',
    "/out:$out",
    "/win32icon:$ico",
    "/win32manifest:$(Join-Path $obj 'app.manifest')",
    "/resource:$script,BoCongCuWindows.ps1",
    '/reference:System.Windows.Forms.dll',
    "/reference:$sma",
    (Join-Path $here 'launcher.cs'),
    (Join-Path $obj 'AssemblyInfo.cs')
)
& $csc @cscArgs
if ($LASTEXITCODE -ne 0) { throw "Biên dịch thất bại (mã $LASTEXITCODE)." }
$fi = Get-Item $out
Write-Host ("Đã tạo: {0}  ({1:N0} KB)" -f $fi.FullName, ($fi.Length / 1KB))
if ($TestNoAdmin -or $OutFile) { return }

# 6. Tao dist\version.json cho tinh nang tu cap nhat
#    Lay link va "notes" tu file version.json o thu muc goc (ban sua "notes" o do truoc khi build),
#    tu dien phien ban, ngay phat hanh va ma SHA-256 cua file exe vua tao.
$srcJson = Join-Path $root 'version.json'
$meta = $null
if (Test-Path $srcJson) { $meta = [IO.File]::ReadAllText($srcJson, [Text.Encoding]::UTF8).TrimStart([char]0xFEFF) | ConvertFrom-Json }
$exeUrl   = if ($meta -and $meta.exe) { [string]$meta.exe } else { 'https://blogchiasekienthuc.com/bocongcuwindows/BoCongCuWindows.exe' }
$download = if ($meta -and $meta.download) { [string]$meta.download } else { 'https://blogchiasekienthuc.com/thu-thuat-hay/bo-cong-cu-windows.html' }
$notes    = if ($meta -and $meta.notes) { @($meta.notes) } else { @() }
$sha = (Get-FileHash -LiteralPath $out -Algorithm SHA256).Hash
$esc = { param($s) ([string]$s).Replace('\', '\\').Replace('"', '\"') }
$notesJson = ($notes | ForEach-Object { '    "' + (& $esc $_) + '"' }) -join ",`r`n"
$json = @"
{
  "version": "$ver",
  "date": "$(Get-Date -Format 'dd/MM/yyyy')",
  "download": "$(& $esc $download)",
  "exe": "$(& $esc $exeUrl)",
  "sha256": "$sha",
  "notes": [
$notesJson
  ]
}
"@
[void]($json | ConvertFrom-Json)   # kiem tra JSON hop le
$outJson = Join-Path $dist 'version.json'
[IO.File]::WriteAllText($outJson, $json, (New-Object Text.UTF8Encoding($false)))
Write-Host "Đã tạo: $outJson"
Write-Host "SHA-256: $sha"
Write-Host ''
Write-Host "Tải 2 file trong thư mục dist lên hosting, vào thư mục: $($exeUrl.Substring(0, $exeUrl.LastIndexOf('/') + 1))"
