param(
  [ValidateSet('apply','remove')][string]$Mode = 'apply',
  [string]$GameRoot = '',
  [string]$RPCS3Root = '',
  [string]$Options = '',   # 예: 'vib,stick' / 'vib' / 'stick' / 'none' (생략하면 선택 창)
  [switch]$NoPrompt
)
# 건담무쌍 (ガンダム無双, PS3 BLJM60018) 한글패치 적용/제거 스크립트 (Windows PowerShell 5.1 이상)
# 본 한글패치는 개인이 제작한 비공식·비상업적 팬 한글패치입니다. / by Yonggary6425
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$cfg = Get-Content -LiteralPath (Join-Path $here 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$XD = Join-Path $here 'xdelta3.exe'
$TMP = $null
$EBOOT = $null
$CHOSEN = @{}

function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Sha([string]$p) { (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash.ToLowerInvariant() }
function CleanupTmp { if ($TMP -and (Test-Path -LiteralPath $TMP)) { Remove-Item -LiteralPath $TMP -Recurse -Force -ErrorAction SilentlyContinue } }
function NewTmp([string]$base) {
  $script:TMP = Join-Path $base ('_hanpatch_tmp_' + $cfg.titleId)
  if (Test-Path -LiteralPath $TMP) { Remove-Item -LiteralPath $TMP -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $TMP | Out-Null
}
function NeedSpace([string]$path, [int64]$bytes) {
  $drive = New-Object System.IO.DriveInfo ([System.IO.Path]::GetPathRoot([System.IO.Path]::GetFullPath($path)))
  if ($drive.AvailableFreeSpace -lt $bytes) { throw ('디스크 여유 공간이 부족합니다. 필요: 약 ' + [Math]::Round($bytes / 1GB, 1) + 'GB (' + $drive.Name + ')') }
}
# 원본 + 차이(xdelta) -> 한글판 파일, 해시 확인
function XdApply([string]$src, [object]$f, [string]$out) {
  if (-not (Test-Path -LiteralPath $XD)) { throw 'xdelta3.exe가 없습니다. 압축을 다시 풀어 주세요.' }
  $delta = Join-Path $here ('delta\' + $f.delta)
  $o = & $XD -d -f -B 1073741824 -s $src $delta $out 2>&1
  if ($LASTEXITCODE -ne 0) { throw ('원본 데이터가 달라 한글 데이터를 만들 수 없습니다(xdelta): ' + $f.dst + ' ' + ($o -join ' ')) }
  if ((Get-Item -LiteralPath $out).Length -ne [int64]$f.size -or (Sha $out) -ne $f.sha256) { throw ('만든 파일이 한글판과 다릅니다: ' + $f.dst) }
}
# EBOOT.BIN(암호화 SELF) -> RPCS3로 복호화한 ELF. 패치 차이는 복호화된 원본 기준
function DecryptEboot([string]$eboot, [string[]]$rpcs3List) {
  $work = Join-Path $TMP 'eboot'; New-Item -ItemType Directory -Force -Path $work | Out-Null
  $copy = Join-Path $work 'EBOOT.BIN'; Copy-Item -LiteralPath $eboot -Destination $copy -Force
  $f = $script:EBOOT   # 주의: 매개변수 $eboot와 대소문자만 달라 같은 변수로 취급되므로 script: 범위로 읽음
  if ((Sha $copy) -eq $f.elfSha) { return $copy }   # 이미 복호화된 원본 ELF
  foreach ($rp in $rpcs3List) {
    $exe = Join-Path $rp 'rpcs3.exe'; if (-not (Test-Path -LiteralPath $exe)) { continue }
    Say ('  RPCS3로 원본 EBOOT.BIN 복호화 중: ' + $rp)
    $elf = Join-Path $work 'EBOOT.elf'; Remove-Item -LiteralPath $elf -Force -ErrorAction SilentlyContinue
    $p = Start-Process -FilePath $exe -ArgumentList @('--decrypt', ('"' + $copy + '"')) -WorkingDirectory $rp -PassThru -WindowStyle Hidden
    if (-not $p.WaitForExit(180000)) { try { $p.Kill() } catch { } }
    if ((Test-Path -LiteralPath $elf) -and (Sha $elf) -eq $f.elfSha) { return $elf }
    $why = if (Test-Path -LiteralPath $elf) { '결과 파일 해시 불일치' } else { '결과 파일 없음' }
    Say ('    이 RPCS3로는 복호화하지 못했습니다. (' + $why + ', 종료 코드 ' + $p.ExitCode + ')') 'DarkYellow'
  }
  throw 'EBOOT.BIN을 복호화하지 못했습니다. RPCS3(0.0.30 이후 버전)가 필요합니다. rpcs3.exe가 있는 폴더를 지정해 다시 실행하세요.'
}
function IsGameRoot([string]$p) { return ($p -and (Test-Path -LiteralPath (Join-Path $p 'PS3_GAME\USRDIR\LINKDATA.BNS'))) }
function IsIso([string]$p) { return ($p -and $p.ToLowerInvariant().EndsWith('.iso') -and (Test-Path -LiteralPath $p -PathType Leaf)) }
function ResolveTarget([string]$g) {
  $g = $g.Trim().Trim('"').TrimEnd('\')
  if (IsIso $g) { return $g }
  if (IsGameRoot $g) { return $g }
  foreach ($up in @((Split-Path -Parent $g), (Split-Path -Parent (Split-Path -Parent $g)))) { if (IsGameRoot $up) { return $up } }
  return $null
}
function FindGameRoot {
  if ($GameRoot) {
    $r = ResolveTarget $GameRoot
    if ($r) { return $r }
    throw "게임 폴더나 ISO 파일이 아닙니다: $GameRoot`n(PS3_GAME 폴더가 들어 있는 폴더 또는 .iso 파일을 지정하세요)"
  }
  $p = Split-Path -Parent (Split-Path -Parent $here)
  for ($k = 0; $k -lt 4 -and $p; $k++) { if (IsGameRoot $p) { return $p }; $p = Split-Path -Parent $p }
  if ($NoPrompt) { throw '게임 폴더를 찾지 못했습니다.' }
  Say ''
  Say '게임 폴더(PS3_GAME 폴더가 들어 있는 폴더) 또는 ISO 파일을 이 창에 끌어다 놓고 Enter를 누르세요.' 'Yellow'
  $in = Read-Host '(그냥 Enter를 누르면 폴더 선택 창이 뜹니다)'
  if ($in.Trim()) { $r = ResolveTarget $in; if ($r) { return $r }; throw "게임 폴더나 ISO 파일이 아닙니다: $in" }
  try {
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = $cfg.name + ' 게임 폴더(PS3_GAME 폴더가 들어 있는 폴더)를 선택하세요.'
    if ($dlg.ShowDialog() -eq 'OK' -and (IsGameRoot $dlg.SelectedPath)) { return $dlg.SelectedPath }
  } catch { }
  throw '게임 폴더를 찾지 못했습니다. PS3_GAME 폴더가 들어 있는 폴더 또는 ISO 파일을 지정하세요.'
}

# ================================================================ RPCS3
function FindRPCS3 {
  $found = New-Object System.Collections.ArrayList
  foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
    if ($d.DriveType -ne 'Fixed' -or -not $d.IsReady) { continue }
    $level = @($d.RootDirectory.FullName)
    for ($depth = 0; $depth -lt 3; $depth++) {
      $next = @()
      foreach ($dir in $level) {
        try { $subs = [System.IO.Directory]::GetDirectories($dir) } catch { continue }
        foreach ($sd in $subs) {
          $nm = [System.IO.Path]::GetFileName($sd)
          if ($nm -match '^(\$|Windows$|Program Files|ProgramData$|System Volume|Recovery$|AppData$|node_modules$)') { continue }
          if ([System.IO.File]::Exists([System.IO.Path]::Combine($sd, 'rpcs3.exe')) -and [System.IO.Directory]::Exists([System.IO.Path]::Combine($sd, 'dev_hdd1'))) { [void]$found.Add($sd) }
          $next += $sd
        }
      }
      $level = $next
    }
  }
  return $found
}
function AskRPCS3 {
  if ($RPCS3Root) { return @($RPCS3Root.Trim('"').TrimEnd('\')) }
  Say ''
  Say 'RPCS3 폴더를 찾는 중... (원본 EBOOT.BIN 복호화와 예전 데이터 사본 정리에 씁니다)'
  $auto = @(FindRPCS3)
  if ($NoPrompt) { return $auto }
  if ($auto.Count -gt 0) {
    Say '찾은 RPCS3 폴더:' 'Yellow'
    foreach ($a in $auto) { Say ('  ' + $a) }
    $in = Read-Host '이 폴더(들)를 쓰려면 Enter, 다른 RPCS3 폴더면 경로 입력'
  } else {
    Say 'RPCS3 폴더를 자동으로 찾지 못했습니다.' 'Yellow'
    $in = Read-Host 'RPCS3 폴더(rpcs3.exe가 있는 폴더) 경로를 입력하세요'
  }
  $in = $in.Trim().Trim('"').TrimEnd('\')
  if (-not $in) { return $auto }
  if (-not (Test-Path -LiteralPath (Join-Path $in 'rpcs3.exe'))) { Say "  rpcs3.exe가 없는 폴더입니다: $in" 'DarkYellow'; return $auto }
  return @($in) + @($auto | Where-Object { $_ -ne $in })
}
function Tag([string]$p) {
  $h = [System.Security.Cryptography.SHA256]::Create().ComputeHash([System.Text.Encoding]::UTF8.GetBytes($p.ToLowerInvariant()))
  return ([BitConverter]::ToString($h, 0, 4) -replace '-', '')
}
# 게임이 RPCS3 하드디스크 캐시에 복사해 둔 예전 LINKDATA.CNS (일본어 그림) -> 백업 후 삭제 (게임이 새로 복사함)
function ClearCaches([string[]]$rps, [string]$bk) {
  foreach ($rp in $rps) {
    $n = 0
    foreach ($rel in $cfg.caches) {
      $c = Join-Path $rp ($rel -replace '\{T\}', $cfg.titleId)
      if (-not (Test-Path -LiteralPath $c -PathType Leaf)) { continue }
      if ($bk) {
        $saved = Join-Path $bk ('cache\' + (Tag $rp) + '\' + ($rel -replace '\{T\}', $cfg.titleId))
        if (-not (Test-Path -LiteralPath $saved)) { New-Item -ItemType Directory -Force -Path (Split-Path -Parent $saved) | Out-Null; Move-Item -LiteralPath $c -Destination $saved; $n++; continue }
      }
      Remove-Item -LiteralPath $c -Force; $n++
    }
    Say "  RPCS3 캐시 정리($rp): $n 개"
  }
}

# ================================================================ ISO
$isoCs = @'
using System;
using System.IO;
using System.Collections.Generic;
using System.Security.Cryptography;
public class Ps3Iso : IDisposable {
  public FileStream Fs;
  byte[] key;
  ICryptoTransform ecb;
  public List<long> PlainStart = new List<long>();
  public List<long> PlainEnd = new List<long>();
  public bool HasTable;
  public Ps3Iso(string path, byte[] k) {
    Fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20);
    key = k;
    byte[] s0 = new byte[2048];
    Fs.Position = 0; ReadFull(s0, 0, 2048);
    uint n = BE(s0, 0);
    if (n >= 1 && n <= 32 && BE(s0, 4) == 0) {
      HasTable = true;
      for (int i = 0; i < n; i++) { PlainStart.Add(BE(s0, 8 + 8 * i)); PlainEnd.Add(BE(s0, 12 + 8 * i)); }
    }
    if (key != null) {
      Aes aes = Aes.Create(); aes.Mode = CipherMode.ECB; aes.Padding = PaddingMode.None;
      ecb = aes.CreateDecryptor(key, new byte[16]);
    }
  }
  public static uint BE(byte[] b, int o) { return ((uint)b[o] << 24) | ((uint)b[o + 1] << 16) | ((uint)b[o + 2] << 8) | b[o + 3]; }
  void ReadFull(byte[] buf, int off, int n) {
    int got = 0;
    while (got < n) { int r = Fs.Read(buf, off + got, n - got); if (r <= 0) throw new IOException("ISO file is shorter than expected"); got += r; }
  }
  public bool IsEnc(long sec) {
    if (key == null || !HasTable) return false;
    for (int i = 0; i < PlainStart.Count; i++) if (sec >= PlainStart[i] && sec <= PlainEnd[i]) return false;
    return true;
  }
  void ReadSectors(long sec, int cnt, byte[] buf) {
    Fs.Position = sec * 2048; ReadFull(buf, 0, cnt * 2048);
    if (key == null) return;
    for (int i = 0; i < cnt; i++) {
      long s = sec + i; if (!IsEnc(s)) continue;
      int o = i * 2048;
      byte[] p = ecb.TransformFinalBlock(buf, o, 2048);
      for (int b = 2047; b >= 16; b--) p[b] ^= buf[o + b - 16];
      p[12] ^= (byte)(s >> 24); p[13] ^= (byte)(s >> 16); p[14] ^= (byte)(s >> 8); p[15] ^= (byte)s;
      Buffer.BlockCopy(p, 0, buf, o, 2048);
    }
  }
  public byte[] ReadBytes(long pos, int n) {
    long s0 = pos / 2048; long s1 = (pos + n + 2047) / 2048; int cnt = (int)(s1 - s0);
    byte[] buf = new byte[cnt * 2048]; ReadSectors(s0, cnt, buf);
    byte[] r = new byte[n]; Buffer.BlockCopy(buf, (int)(pos - s0 * 2048), r, 0, n); return r;
  }
  public void CopyTo(Stream dst, long from, long len, long to) {
    dst.Position = to; const int CH = 4096; byte[] buf = new byte[CH * 2048]; long sec = from / 2048; long left = len;
    while (left > 0) {
      long need = Math.Min(left, (long)CH * 2048); int cnt = (int)((need + 2047) / 2048);
      ReadSectors(sec, cnt, buf); dst.Write(buf, 0, (int)need); left -= need; sec += cnt;
    }
  }
  public static byte[] D1ToKey(byte[] d1) {
    Aes aes = Aes.Create(); aes.Mode = CipherMode.CBC; aes.Padding = PaddingMode.None;
    byte[] k = new byte[] { 0x38, 0x0B, 0xCF, 0x0B, 0x53, 0x45, 0x5B, 0x3C, 0x78, 0x17, 0xAB, 0x4F, 0xA3, 0xBA, 0x90, 0xED };
    byte[] iv = new byte[] { 0x69, 0x47, 0x47, 0x72, 0xAF, 0x6F, 0xDA, 0xB3, 0x42, 0x74, 0x3A, 0xEF, 0xAA, 0x18, 0x62, 0x87 };
    return aes.CreateEncryptor(k, iv).TransformFinalBlock(d1, 0, 16);
  }
  public void Dispose() { Fs.Dispose(); }
}
'@
if (-not ('Ps3Iso' -as [type])) {
  if ($PSVersionTable.PSEdition -eq 'Core') { Add-Type -TypeDefinition $isoCs } else { Add-Type -TypeDefinition $isoCs -ReferencedAssemblies 'System.Core' }
}
function U32LE([byte[]]$b, [int]$o) { return [uint32]([BitConverter]::ToUInt32($b, $o)) }
function Both32([uint32]$v) { $le = [BitConverter]::GetBytes($v); $be = [BitConverter]::GetBytes($v); [Array]::Reverse($be); return ,([byte[]]($le + $be)) }
function BE32([uint32]$v) { $be = [BitConverter]::GetBytes($v); [Array]::Reverse($be); return ,$be }
function WriteAt($fs, [int64]$pos, [byte[]]$b) { $fs.Position = $pos; $fs.Write($b, 0, $b.Length) }
function ReadTree($r, [int64]$rootLba, [int64]$rootSize, [bool]$joliet) {
  $files = New-Object System.Collections.ArrayList; $dirs = New-Object System.Collections.ArrayList; $seen = @{}
  $stack = New-Object System.Collections.Stack; $stack.Push(@($rootLba, $rootSize, ''))
  while ($stack.Count -gt 0) {
    $it = $stack.Pop(); $lba = [int64]$it[0]; $size = [int64]$it[1]; $path = $it[2]
    if ($seen.ContainsKey($lba)) { continue }; $seen[$lba] = 1
    if ($size -le 0 -or $size -gt 16MB) { throw '디렉터리 정보를 읽을 수 없습니다.' }
    [void]$dirs.Add(@{ lba = $lba; size = $size; path = $path })
    $b = $r.ReadBytes($lba * 2048, [int]$size); $o = 0
    while ($o -lt $size) {
      $len = [int]$b[$o]
      if ($len -eq 0) { $o = [int]([Math]::Floor($o / 2048) + 1) * 2048; continue }
      if ($o + 33 -gt $size) { break }
      $elba = [int64](U32LE $b ($o + 2)); $dlen = [int64](U32LE $b ($o + 10)); $flags = $b[$o + 25]; $nl = [int]$b[$o + 32]
      if (-not ($nl -eq 1 -and $b[$o + 33] -le 1)) {
        if ($joliet) { $name = [System.Text.Encoding]::BigEndianUnicode.GetString($b, $o + 33, $nl) } else { $name = [System.Text.Encoding]::ASCII.GetString($b, $o + 33, $nl) }
        $sc = $name.IndexOf(';'); if ($sc -ge 0) { $name = $name.Substring(0, $sc) }
        $name = $name.TrimEnd('.')
        $full = if ($path) { $path + '/' + $name } else { $name }
        if ($flags -band 2) { $stack.Push(@($elba, $dlen, $full)) }
        else { [void]$files.Add([pscustomobject]@{ path = $full.ToUpperInvariant(); lba = $elba; size = $dlen; flags = $flags; rec = ($lba * 2048 + $o) }) }
      }
      $o += $len
    }
  }
  return @{ files = $files; dirs = $dirs }
}
# 같은 이름의 기록(2GB가 넘는 파일은 1GB 단위 여러 조각=멀티 익스텐트) -> 경로별 조각 목록(기록 순서)
function Extents($files) {
  $m = @{}
  foreach ($f in ($files | Sort-Object rec)) { if (-not $m.ContainsKey($f.path)) { $m[$f.path] = New-Object System.Collections.ArrayList }; [void]$m[$f.path].Add($f) }
  foreach ($k in @($m.Keys)) { $t = [int64]0; foreach ($e in $m[$k]) { $t += [int64]$e.size }; foreach ($e in $m[$k]) { $e | Add-Member -NotePropertyName total -NotePropertyValue $t -Force } }
  return $m
}
function CopyExtents($r, $ext, $dst) {
  $pos = [int64]0
  foreach ($e in $ext) { $r.CopyTo($dst, [int64]$e.lba * 2048, [int64]$e.size, $pos); $pos += [int64]$e.size }
}
function AnalyzeIso($r) {
  $pvdPos = $null; $svdPos = @(); $sec = 16; $udf = $false
  while ($sec -lt 64) {
    $d = $r.ReadBytes($sec * 2048, 2048); $id = [System.Text.Encoding]::ASCII.GetString($d, 1, 5)
    if ($id -eq 'CD001') {
      if ($d[0] -eq 1 -and $pvdPos -eq $null) { $pvdPos = $sec * 2048; $pvd = $d }
      elseif ($d[0] -eq 2 -and $d[88] -eq 0x25 -and $d[89] -eq 0x2F) { $svdPos += ,($sec * 2048) }
      elseif ($d[0] -eq 255) { break }
    } elseif ($id -eq 'NSR02' -or $id -eq 'NSR03') { $udf = $true }
    elseif ($id -ne 'BEA01' -and $id -ne 'TEA01' -and $id -ne 'BOOT2') { break }
    $sec++
  }
  if ($pvdPos -eq $null) { throw 'ISO9660 형식이 아닙니다.' }
  $trees = @(); $trees += ,(ReadTree $r ([int64](U32LE $pvd 158)) ([int64](U32LE $pvd 166)) $false)
  foreach ($sp in $svdPos) { $sv = $r.ReadBytes($sp, 2048); $trees += ,(ReadTree $r ([int64](U32LE $sv 158)) ([int64](U32LE $sv 166)) $true) }
  $P = Extents $trees[0].files
  if (-not $P.ContainsKey('PS3_GAME/USRDIR/LINKDATA.BNS')) { throw 'NOBNS' }
  $bns = @($P['PS3_GAME/USRDIR/LINKDATA.BNS'])
  if ([int64]$bns[0].total -ne [int64]$cfg.check.size) { throw 'OTHERGAME' }
  # 빠른 원본 확인: LINKDATA.BNS 앞부분(목차) 해시
  $head = $r.ReadBytes([int64]$bns[0].lba * 2048, [int]$cfg.check.headBytes)
  $sha = [System.Security.Cryptography.SHA256]::Create()
  $h = ([BitConverter]::ToString($sha.ComputeHash($head)) -replace '-', '').ToLowerInvariant()
  return @{ ok = ($h -eq $cfg.check.headSha); pvdPos = $pvdPos; svdPos = $svdPos; pvd = $pvd; trees = $trees; P = $P; udf = $udf }
}
function FindDiscKey([string]$isoPath) {
  $base = Join-Path (Split-Path -Parent $isoPath) ([System.IO.Path]::GetFileNameWithoutExtension($isoPath))
  foreach ($ext in @('.dkey', '.key')) {
    $p = $base + $ext
    if (Test-Path -LiteralPath $p) {
      $raw = [System.IO.File]::ReadAllBytes($p); $txt = [System.Text.Encoding]::ASCII.GetString($raw)
      $m = [regex]::Match($txt, '(?i)(?:0x)?([0-9a-f]{32})')
      if ($m.Success) { $hx = $m.Groups[1].Value; $k = New-Object byte[] 16; for ($i = 0; $i -lt 16; $i++) { $k[$i] = [Convert]::ToByte($hx.Substring($i * 2, 2), 16) }; return ,$k }
      if ($raw.Length -eq 16) { return ,$raw }
    }
  }
  $fs = [System.IO.File]::Open($isoPath, 'Open', 'Read', 'Read')
  try { $h = New-Object byte[] 4096; $fs.Position = 0; [void]$fs.Read($h, 0, 4096) } finally { $fs.Dispose() }
  if ($h[0xF70] -eq [byte][char]'E' -or $h[0xF70] -eq [byte][char]'e') { $d1 = New-Object byte[] 16; [Array]::Copy($h, 0xF80, $d1, 0, 16); return ,([Ps3Iso]::D1ToKey($d1)) }
  return $null
}
function PatchIso([string]$isoPath) {
  Say "ISO 파일: $isoPath"
  $outPath = Join-Path (Split-Path -Parent $isoPath) ([System.IO.Path]::GetFileNameWithoutExtension($isoPath) + '_KOR.iso')
  if ($Mode -eq 'remove') {
    Say 'ISO 패치는 원본 ISO를 건드리지 않고 새 ISO(_KOR.iso)를 만드는 방식입니다.' 'Yellow'
    Say '한글패치를 지우려면 _KOR.iso 파일을 삭제하고 원본 ISO를 그대로 쓰면 됩니다.' 'Yellow'
    return
  }
  if ([System.IO.Path]::GetFileNameWithoutExtension($isoPath).EndsWith('_KOR')) { throw '이미 한글패치로 만든 ISO입니다. 원본 ISO를 지정하세요.' }
  if (Test-Path -LiteralPath $outPath) { throw ('이미 같은 이름의 한글판 ISO가 있습니다. 지우거나 옮긴 뒤 다시 실행하세요: ' + $outPath) }
  Say 'ISO 확인 중...'
  $key = FindDiscKey $isoPath
  $tries = @(); if ($key) { $tries += ,$key }; $tries += ,$null
  $r = $null; $A = $null; $why = ''; $selKey = $null
  foreach ($k in $tries) {
    $cand = [Ps3Iso]::new($isoPath, [byte[]]$k)
    try { $info = AnalyzeIso $cand } catch { $why = $_.Exception.Message; $cand.Dispose(); continue }
    if ($info.ok) { $r = $cand; $A = $info; $selKey = $k; break }
    $why = 'HASH'; $cand.Dispose()
  }
  if (-not $A) {
    if ($why -eq 'OTHERGAME') { throw ('이 패치가 지원하는 게임(' + $cfg.titleId + ')의 ISO가 아닙니다.') }
    if ($why -eq 'NOBNS') { throw '이 ISO에서 PS3_GAME/USRDIR/LINKDATA.BNS 를 찾지 못했습니다.' }
    if (-not $key) { throw ("원본 데이터를 확인할 수 없습니다. 암호화된 ISO(Redump 등)라면 ISO와 같은 폴더에 같은 이름의 .dkey 파일(디스크 키)을 두고 다시 실행하세요.`n예: " + [System.IO.Path]::GetFileNameWithoutExtension($isoPath) + '.dkey') }
    throw '원본 ISO가 아니거나 디스크 키(.dkey)가 맞지 않습니다. 수정되지 않은 원본 ISO와 맞는 .dkey 파일을 사용하세요.'
  }
  $rps = @(AskRPCS3)
  $ok = $false
  try {
    $trees = $A.trees; $P = $A.P
    $oldTotal = [int64](U32LE $A.pvd 80)
    NeedSpace $outPath ([int64]$r.Fs.Length + 3GB)
    NewTmp (Split-Path -Parent $outPath)
    # 원본 파일 꺼내기 -> 확인 -> 한글판 만들기
    $made = @{}
    foreach ($f in @($cfg.files) + @($EBOOT)) {
      $key2 = ($f.dst -replace '\\', '/').ToUpperInvariant()
      if (-not $P.ContainsKey($key2)) { throw ("ISO에서 $key2 을(를) 찾지 못했습니다.") }
      $ext = @($P[$key2])
      if ([int64]$ext[0].total -ne [int64]$f.origSize) { throw ('원본 ' + $f.dst + ' 크기가 다릅니다. 지원하지 않는 판본이거나 수정된 ISO입니다.') }
      $orig = Join-Path $TMP ('orig_' + (Split-Path -Leaf $f.dst))
      $os = [System.IO.File]::Open($orig, 'Create', 'ReadWrite', 'None')
      try { CopyExtents $r $ext $os } finally { $os.Dispose() }
      Say ('  확인: ' + $f.dst)
      if ((Sha $orig) -ne $f.origSha) { throw ('원본 ' + $f.dst + ' 이(가) 달라 한글판을 만들 수 없습니다. 수정되지 않은 원본 ISO가 필요합니다.') }
      $src = $orig
      if ($f.elfSha) { $src = DecryptEboot $orig $rps }
      $out = Join-Path $TMP ('new_' + (Split-Path -Leaf $f.dst))
      Say ('  한글 데이터 만드는 중: ' + $f.dst)
      XdApply $src $f $out
      Remove-Item -LiteralPath $orig -Force
      $made[$key2] = $out
    }
    if ($selKey) { Say '암호화된 ISO입니다. 복호화된 한글판 ISO로 만듭니다.' }
    Say "새 ISO를 만드는 중: $outPath"
    Say '(원본 ISO는 그대로 둡니다. 몇 분 걸릴 수 있습니다)'
    $dst = [System.IO.File]::Open($outPath, 'Create', 'ReadWrite', 'None')
    try {
      $r.CopyTo($dst, 0, $oldTotal * 2048, 0)
      $next = $oldTotal
      $rmap = @{}
      foreach ($k2 in $made.Keys) {
        $ext = @($P[$k2]); $first = [int64]$ext[0].lba
        $len = (Get-Item -LiteralPath $made[$k2]).Length
        # 조각들이 이어져 있으면 그 자리 전체가 쓸 수 있는 공간
        $contig = $true; for ($q = 1; $q -lt $ext.Count; $q++) { if ([int64]$ext[$q].lba -ne [int64]$ext[$q-1].lba + [int64]([Math]::Ceiling([int64]$ext[$q-1].size / 2048.0))) { $contig = $false } }
        $lastE = $ext[$ext.Count - 1]
        $room = ([int64]$lastE.lba + [int64]([Math]::Ceiling([int64]$lastE.size / 2048.0)) - $first) * 2048
        $prevSum = [int64]0; for ($q = 0; $q -lt $ext.Count - 1; $q++) { $prevSum += [int64]$ext[$q].size }
        if ($ext.Count -gt 1 -and (-not $contig -or $len -le $prevSum -or $len -gt $room)) { throw ('지원하지 않는 ISO 구조입니다(' + $k2 + '). 폴더로 풀어서 패치하세요.') }
        if ($len -le $room) { $lba = $first } else { $lba = $next; $next += [int64]([Math]::Ceiling($len / 2048.0)) }
        $src = [System.IO.File]::OpenRead($made[$k2])
        try { $dst.Position = $lba * 2048; $src.CopyTo($dst, 16MB) } finally { $src.Dispose() }
        $pad = [int64]([Math]::Ceiling($len / 2048.0)) * 2048 - $len
        if ($pad -gt 0) { WriteAt $dst ($lba * 2048 + $len) (New-Object byte[] $pad) }
        if ($lba -eq $first -and $room -gt $len + $pad) { WriteAt $dst ($lba * 2048 + $len + $pad) (New-Object byte[] ($room - $len - $pad)) }
        # 조각별 새 위치/크기 (마지막 조각만 크기가 바뀜)
        $sizes = @(); for ($q = 0; $q -lt $ext.Count - 1; $q++) { $sizes += [int64]$ext[$q].size }; $sizes += ([int64]$len - $prevSum)
        $rmap[$k2] = @{ lba = $lba; sizes = $sizes }
        Say ('  교체: ' + $k2)
      }
      $newTotal = $next
      $dst.SetLength($newTotal * 2048)
      foreach ($t in $trees) {
        $G = Extents $t.files
        foreach ($k2 in $rmap.Keys) {
          if (-not $G.ContainsKey($k2)) { continue }
          $ext = @($G[$k2]); if ($ext.Count -ne $rmap[$k2].sizes.Count) { throw ('ISO 폴더 정보가 서로 다릅니다: ' + $k2) }
          $l = [int64]$rmap[$k2].lba
          for ($q = 0; $q -lt $ext.Count; $q++) {
            WriteAt $dst ($ext[$q].rec + 2) (Both32 ([uint32]$l)); WriteAt $dst ($ext[$q].rec + 10) (Both32 ([uint32]$rmap[$k2].sizes[$q]))
            $l += [int64]([Math]::Ceiling([int64]$rmap[$k2].sizes[$q] / 2048.0))
          }
        }
      }
      WriteAt $dst ($A.pvdPos + 80) (Both32 ([uint32]$newTotal))
      foreach ($sp in $A.svdPos) { WriteAt $dst ($sp + 80) (Both32 ([uint32]$newTotal)) }
      if ($r.HasTable) {
        $n = $r.PlainStart.Count
        WriteAt $dst 0 (New-Object byte[] (8 + 8 * $n))
        WriteAt $dst 0 (BE32 1); WriteAt $dst 8 (BE32 0); WriteAt $dst 12 (BE32 ([uint32]($newTotal - 1)))
      }
      $h = $r.ReadBytes(0xF70, 1)
      if ($selKey -and ($h[0] -eq [byte][char]'E' -or $h[0] -eq [byte][char]'e')) { WriteAt $dst 0xF70 ([System.Text.Encoding]::ASCII.GetBytes('Decrypted 3K ISO')) }
      $dst.Flush(); $ok = $true
    } finally {
      $dst.Dispose()
      if (-not $ok -and (Test-Path -LiteralPath $outPath)) { Remove-Item -LiteralPath $outPath -Force }
    }
  } finally { $r.Dispose(); CleanupTmp }
  ClearCaches $rps $null
  Say ''
  Say '한글패치 ISO 생성 완료!' 'Green'
  foreach ($t in (OptionText $CHOSEN)) { Say ('  ' + $t) }
  Say ('새 ISO: ' + $outPath) 'Green'
  Say '원본 ISO는 바뀌지 않았습니다. 새 ISO로 게임을 실행하세요.'
}

# ================================================================ 선택 사항 (진동 / 오른쪽 스틱 반전)
# 한글화(일부 단어 수정 포함)는 항상 적용. 선택 사항에 따라 EBOOT.BIN 차이 파일 4종 중 하나를 씀.
function OptionText([hashtable]$c) {
  $t = @(); foreach ($o in $cfg.options) { $t += ($o.label + ': ' + $(if ($c[$o.key]) { '적용' } else { '적용 안 함' })) }; return $t
}
function ChooseOptions {
  $c = @{}; foreach ($o in $cfg.options) { $c[$o.key] = [bool]$o.default }
  if ($Options) {
    $want = @($Options.ToLowerInvariant() -split '[,; ]+' | Where-Object { $_ })
    foreach ($o in $cfg.options) { $c[$o.key] = ($want -contains $o.key) }
    return $c
  }
  if ($NoPrompt) { return $c }
  $boxes = @{}; $res = $null
  try {
    Add-Type -AssemblyName System.Windows.Forms; Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()
    $f = New-Object System.Windows.Forms.Form
    $f.Text = $cfg.name + ' 한글패치 ' + $cfg.version
    $f.FormBorderStyle = 'FixedDialog'; $f.MaximizeBox = $false; $f.MinimizeBox = $false; $f.StartPosition = 'CenterScreen'; $f.TopMost = $true
    $f.Font = New-Object System.Drawing.Font('Malgun Gothic', 10)
    $y = 16
    $l = New-Object System.Windows.Forms.Label; $l.Location = New-Object System.Drawing.Point(18, $y); $l.Size = New-Object System.Drawing.Size(440, 46)
    $l.Text = "한글화(일부 단어 수정 포함)는 항상 적용됩니다.`r`n아래 선택 사항은 원하는 것만 체크하세요."; $f.Controls.Add($l); $y += 56
    $base = New-Object System.Windows.Forms.CheckBox; $base.Location = New-Object System.Drawing.Point(22, $y); $base.Size = New-Object System.Drawing.Size(430, 28)
    $base.Text = '한글화 (필수)'; $base.Checked = $true; $base.Enabled = $false; $f.Controls.Add($base); $y += 34
    foreach ($o in $cfg.options) {
      $cb = New-Object System.Windows.Forms.CheckBox; $cb.Location = New-Object System.Drawing.Point(22, $y); $cb.Size = New-Object System.Drawing.Size(430, 28)
      $cb.Text = $o.label; $cb.Checked = $c[$o.key]; $f.Controls.Add($cb); $boxes[$o.key] = $cb; $y += 34
    }
    $ok = New-Object System.Windows.Forms.Button; $ok.Text = '적용'; $ok.Location = New-Object System.Drawing.Point(262, ($y + 12)); $ok.Size = New-Object System.Drawing.Size(92, 34); $ok.DialogResult = 'OK'
    $no = New-Object System.Windows.Forms.Button; $no.Text = '취소'; $no.Location = New-Object System.Drawing.Point(362, ($y + 12)); $no.Size = New-Object System.Drawing.Size(92, 34); $no.DialogResult = 'Cancel'
    $f.Controls.Add($ok); $f.Controls.Add($no); $f.AcceptButton = $ok; $f.CancelButton = $no; $f.ClientSize = New-Object System.Drawing.Size(472, ($y + 62))
    $res = [string]$f.ShowDialog()
    foreach ($o in $cfg.options) { $c[$o.key] = $boxes[$o.key].Checked }
    $f.Dispose()
  } catch { $res = $null }
  if ($res -eq 'OK') { return $c }
  if ($res) { throw '취소했습니다. 아무것도 바꾸지 않았습니다.' }
  # 선택 창을 띄울 수 없으면 콘솔에서 묻기
  Say ''
  Say '한글화(일부 단어 수정 포함)는 항상 적용됩니다. 아래 선택 사항을 고르세요.' 'Yellow'
  foreach ($o in $cfg.options) {
    $d = if ($c[$o.key]) { 'Y' } else { 'N' }
    $in = Read-Host ($o.label + ' - 적용할까요? (Y/N, 그냥 Enter = ' + $d + ')')
    if ($in.Trim()) { $c[$o.key] = ($in.Trim().ToUpperInvariant() -eq 'Y') }
  }
  return $c
}
function SetEboot([hashtable]$c) {
  $k = if ($c['vib'] -and $c['stick']) { 'both' } elseif ($c['vib']) { 'vib' } elseif ($c['stick']) { 'stick' } else { 'base' }
  $v = $cfg.eboot.variants.$k; $e = $cfg.eboot
  $script:EBOOT = [pscustomobject]@{ dst = $e.dst; origSize = $e.origSize; origSha = $e.origSha; elfSha = $e.elfSha; size = $v.size; sha256 = $v.sha256; delta = $v.delta; deltaSha = $v.deltaSha; variant = $k }
}

# ================================================================ 시작
Say '============================================================' 'Cyan'
Say (' ' + $cfg.name + ' 한글패치 ' + $cfg.version + ' (xdelta)') 'Cyan'
Say ' 본 한글패치는 개인이 제작한 비공식·비상업적 팬 한글패치입니다.' 'Cyan'
Say ' by Yonggary6425 (용가리)' 'Cyan'
Say '============================================================' 'Cyan'
Say '게임과 RPCS3를 완전히 종료한 상태에서 진행하세요.' 'Yellow'

$root = FindGameRoot
if ($Mode -eq 'apply') {
  $CHOSEN = ChooseOptions
  Say ''
  Say '적용할 항목:' 'Yellow'
  Say '  한글화 (일부 단어 수정 포함): 적용'
  foreach ($t in (OptionText $CHOSEN)) { Say ('  ' + $t) }
} else { $CHOSEN = @{ vib = $false; stick = $false } }
SetEboot $CHOSEN
try {
  if (IsIso $root) { PatchIso $root; return }
  Say "게임 폴더: $root"
  $bk = Join-Path $root ('_hanpatch_backup_' + $cfg.titleId)
  $statePath = Join-Path $bk 'state.json'
  $all = @($cfg.files) + @($EBOOT)
  if ((Get-Item -LiteralPath (Join-Path $root 'PS3_GAME\USRDIR\LINKDATA.BNS')).Length -notin @([int64]$cfg.check.size, [int64]($cfg.files | Where-Object { $_.dst -like '*LINKDATA.BNS' }).size)) {
    throw ('이 패치가 지원하는 게임(' + $cfg.titleId + ')이 아닙니다. LINKDATA.BNS 크기가 다릅니다.')
  }

  # ------------------------------------------------------------ 제거
  if ($Mode -eq 'remove') {
    if (-not (Test-Path -LiteralPath $statePath)) { throw '이 패치로 적용한 기록(_hanpatch_backup 폴더)이 없습니다. 제거할 것이 없습니다.' }
    $st = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($f in $all) {
      $saved = Join-Path $bk ('files\' + $f.dst); $dst = Join-Path $root $f.dst
      if (Test-Path -LiteralPath $saved) {
        if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Force }
        Move-Item -LiteralPath $saved -Destination $dst; Say ('  복원: ' + $f.dst)
      } else { Say ('  원본 백업이 없어 그대로 둡니다: ' + $f.dst) 'DarkYellow' }
    }
    $rps = @(); if ($st.rpcs3) { $rps = @($st.rpcs3 -split ';' | Where-Object { $_ }) }
    foreach ($rp in $rps) {
      foreach ($rel in $cfg.caches) {
        $r1 = ($rel -replace '\{T\}', $cfg.titleId); $c = Join-Path $rp $r1; $saved = Join-Path $bk ('cache\' + (Tag $rp) + '\' + $r1)
        if (Test-Path -LiteralPath $c) { Remove-Item -LiteralPath $c -Force }
        if (Test-Path -LiteralPath $saved) { New-Item -ItemType Directory -Force -Path (Split-Path -Parent $c) | Out-Null; Move-Item -LiteralPath $saved -Destination $c }
      }
      Say "  RPCS3 캐시 복원($rp)"
    }
    Remove-Item -LiteralPath $bk -Recurse -Force
    Say ''
    Say '한글패치를 제거하고 원본 상태로 되돌렸습니다.' 'Green'
    return
  }

  # ------------------------------------------------------------ 적용
  if (Test-Path -LiteralPath $statePath) {
    $st = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    Say '이전에 적용한 기록이 있어 원본 백업에서 다시 만듭니다. (선택 사항 변경·버전 업데이트 모두 이렇게 됩니다)'
  } else {
    Say '원본 파일 확인 중... (LINKDATA.BNS가 커서 1~2분 걸릴 수 있습니다)'
    foreach ($f in $all) {
      $p = Join-Path $root $f.dst
      if (-not (Test-Path -LiteralPath $p)) { throw ('원본 ' + $f.dst + ' 이(가) 없습니다.') }
      $len = (Get-Item -LiteralPath $p).Length
      if ($len -eq [int64]$f.size -and (Sha $p) -eq $f.sha256) { throw ('이미 한글판으로 바뀐 파일이 있습니다(' + $f.dst + '). 원본 게임 파일로 되돌린 뒤 다시 실행하세요.') }
      $okSha = ($len -eq [int64]$f.origSize -and (Sha $p) -eq $f.origSha)
      if (-not $okSha -and $f.elfSha -and (Sha $p) -eq $f.elfSha) { $okSha = $true }
      if (-not $okSha) { throw ('원본 ' + $f.dst + ' 이(가) 아닙니다. 다른 한글패치나 수정이 적용된 상태입니다. 원본 게임 파일로 되돌린 뒤 다시 실행하세요.') }
    }
    $st = [pscustomobject]@{ rpcs3 = ''; version = $cfg.version }
  }
  $rps = @(AskRPCS3)
  NeedSpace $root 3GB
  NewTmp $root
  # 원본을 백업 폴더로 옮김(같은 드라이브라 바로 끝남) -> 원본에서 한글판을 만들어 제자리에 둠
  New-Item -ItemType Directory -Force -Path $bk | Out-Null
  foreach ($f in $all) {
    $p = Join-Path $root $f.dst; $saved = Join-Path $bk ('files\' + $f.dst)
    if (-not (Test-Path -LiteralPath $saved)) { New-Item -ItemType Directory -Force -Path (Split-Path -Parent $saved) | Out-Null; Move-Item -LiteralPath $p -Destination $saved }
  }
  $st | ConvertTo-Json | Set-Content -LiteralPath $statePath -Encoding UTF8
  try {
    foreach ($f in $all) {
      $saved = Join-Path $bk ('files\' + $f.dst); $p = Join-Path $root $f.dst
      $src = $saved; if ($f.elfSha) { $src = DecryptEboot $saved $rps }
      Say ('  한글 데이터 만드는 중: ' + $f.dst)
      $tmpOut = Join-Path $TMP ('new_' + (Split-Path -Leaf $f.dst))
      XdApply $src $f $tmpOut
      if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }
      Move-Item -LiteralPath $tmpOut -Destination $p
      Say ('  교체: ' + $f.dst)
    }
  } catch {
    # 실패하면 원본을 제자리로
    foreach ($f in $all) {
      $saved = Join-Path $bk ('files\' + $f.dst); $p = Join-Path $root $f.dst
      if (Test-Path -LiteralPath $saved) { if (Test-Path -LiteralPath $p) { Remove-Item -LiteralPath $p -Force }; Move-Item -LiteralPath $saved -Destination $p }
    }
    Remove-Item -LiteralPath $bk -Recurse -Force -ErrorAction SilentlyContinue
    throw
  }
  ClearCaches $rps $bk
  if ($rps.Count -gt 0) { $st | Add-Member -NotePropertyName rpcs3 -NotePropertyValue ($rps -join ';') -Force }
  $st | Add-Member -NotePropertyName version -NotePropertyValue $cfg.version -Force
  $st | Add-Member -NotePropertyName options -NotePropertyValue $EBOOT.variant -Force
  $st | ConvertTo-Json | Set-Content -LiteralPath $statePath -Encoding UTF8
  Say ''
  Say '한글패치 적용 완료!' 'Green'
  foreach ($t in (OptionText $CHOSEN)) { Say ('  ' + $t) }
  Say '선택 사항을 바꾸려면 한글패치_적용.bat을 다시 실행하면 됩니다(원본 백업에서 다시 만듭니다).'
  Say ('원본 백업 폴더: ' + $bk + '  (지우지 마세요. 제거할 때 필요합니다)')
} finally { CleanupTmp }
