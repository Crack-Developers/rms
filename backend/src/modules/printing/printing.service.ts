import { execFile, spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import fs from 'node:fs';
import net from 'node:net';
import { promisify } from 'node:util';
import type { FastifyBaseLogger } from 'fastify';
import type { SqliteDb } from '../../db/connection.js';
import { withTransaction } from '../../db/connection.js';
import { formatInr } from '../../common/money.js';
import { formatIstDisplay, nowIso } from '../../common/time.js';
import type { RealtimeHub } from '../../realtime/socket.js';

const execFileAsync = promisify(execFile);

let cachedIsWsl: boolean | null = null;

function isWsl(): boolean {
  if (cachedIsWsl !== null) return cachedIsWsl;
  if (process.platform !== 'linux') {
    cachedIsWsl = false;
    return false;
  }
  if (process.env.WSL_DISTRO_NAME || process.env.WSL_INTEROP) {
    cachedIsWsl = true;
    return true;
  }
  try {
    const version = fs.readFileSync('/proc/version', 'utf8').toLowerCase();
    cachedIsWsl = version.includes('microsoft') || version.includes('wsl');
  } catch {
    cachedIsWsl = false;
  }
  return cachedIsWsl;
}

function runPowerShell(command: string, timeoutMs = 10_000, useEncoded = false): Promise<string> {
  return new Promise((resolve, reject) => {
    const args = useEncoded
      ? ['-NoProfile', '-NonInteractive', '-EncodedCommand', Buffer.from(command, 'utf16le').toString('base64')]
      : ['-NoProfile', '-NonInteractive', '-Command', command];
    const child = spawn('powershell.exe', args, { stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true });
    let stdout = '';
    let stderr = '';
    let finished = false;
    const timer = setTimeout(() => {
      if (finished) return;
      finished = true;
      child.kill();
      reject(new Error(`PowerShell printer command timed out after ${timeoutMs}ms`));
    }, timeoutMs);

    child.stdout.on('data', (chunk) => {
      stdout += String(chunk);
    });
    child.stderr.on('data', (chunk) => {
      stderr += String(chunk);
    });
    child.on('error', (err) => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      reject(err);
    });
    child.on('close', (code) => {
      if (finished) return;
      finished = true;
      clearTimeout(timer);
      if (code !== 0) {
        reject(new Error(stderr.trim() || `PowerShell exited with code ${code}`));
        return;
      }
      resolve(stdout.trim());
    });
  });
}

function mapWindowsPrinterStatus(rawStatus: unknown): 'ONLINE' | 'OFFLINE' | 'UNKNOWN' {
  if (rawStatus === 0 || rawStatus === '0') return 'ONLINE';
  const s = String(rawStatus ?? '').toLowerCase();
  if (!s) return 'UNKNOWN';
  if (s.includes('normal') || s.includes('idle') || s.includes('printing') || s.includes('ready')) {
    return 'ONLINE';
  }
  if (s.includes('offline') || s.includes('error') || s.includes('paused') || s.includes('paper')) {
    return 'OFFLINE';
  }
  return 'UNKNOWN';
}

function isVirtualWindowsPort(portName: string): boolean {
  const p = portName.toLowerCase();
  return p === 'nul:' || p === 'portprompt:' || p === 'file:' || p.startsWith('pdf') || p.includes('onenote');
}

export interface DiscoveredUsbPrinter {
  identifier: string;
  name: string;
  source: string;
  status: string;
}

export interface PrinterRecord {
  id: string;
  branch_id: string;
  name: string;
  connection_type: 'USB' | 'LAN';
  usb_identifier: string | null;
  ip_address: string | null;
  port: number | null;
  role: 'KOT_ONLY' | 'RECEIPT_ONLY' | 'KOT_AND_BILL';
  paper_width_mm: number;
  is_default_kot: number;
  is_default_bill: number;
  priority: number;
  status: 'ONLINE' | 'OFFLINE' | 'UNKNOWN';
  is_active: number;
}

export function getColsForPaperWidth(mm: number): number {
  if (mm <= 58) return 26;
  if (mm <= 76) return 30;
  return 32;
}

export function formatTestReceiptText(input: {
  printerName: string;
  paperWidthMm: number;
  printedAt?: string;
}): string {
  const mm = input.paperWidthMm || 80;
  const w = getColsForPaperWidth(mm);
  const eq = '='.repeat(w);
  const dash = '-'.repeat(w);
  const ruler = Array.from({ length: w }, (_, i) => ((i + 1) % 10 === 0 ? String(((i + 1) / 10) % 10) : '-')).join('');
  return [
    eq,
    centerText('CAMPBEE RMS TEST', w),
    eq,
    padLine('Printer:', input.printerName, w),
    padLine('Paper Width:', `${mm} mm (${w} cols)`, w),
    padLine('Time:', input.printedAt ?? new Date().toLocaleString('en-IN', { timeZone: 'Asia/Kolkata' }), w),
    dash,
    'Status: Connection verified OK',
    centerText(`${mm}mm WIDTH CHECK`, w),
    ruler,
    eq,
  ].join('\n');
}

function padLine(left: string, right: string, width: number): string {
  const cleanL = left.slice(0, Math.max(1, width - right.length - 1));
  const spaces = Math.max(1, width - cleanL.length - right.length);
  return `${cleanL}${' '.repeat(spaces)}${right}`;
}

function centerText(text: string, width: number): string {
  const trimmed = text.trim();
  if (trimmed.length >= width) return trimmed.slice(0, width);
  const leftPad = Math.floor((width - trimmed.length) / 2);
  return `${' '.repeat(leftPad)}${trimmed}`;
}

export function buildEscPosPayload(lines: string[], feedLines = 4): Buffer {
  const ESC_INIT = Buffer.from([0x1b, 0x40]);
  const GS_CUT = Buffer.from([0x1d, 0x56, 0x42, 0x00]);
  const body = Buffer.from(lines.join('\n') + '\n'.repeat(feedLines), 'utf8');
  return Buffer.concat([ESC_INIT, body, GS_CUT]);
}

export function formatKotTicketText(input: {
  branchName: string;
  kotNumber: string;
  roundNumber: number;
  orderNumber: string;
  tableNumber: string | null;
  serviceType: string;
  waiterName: string | null;
  firedAt: string;
  paperWidthMm: number;
  items: Array<{ dishName: string; portionName: string; quantity: number; note?: string | null }>;
  isReprint?: boolean;
}): string {
  const w = getColsForPaperWidth(input.paperWidthMm);
  const sep = '-'.repeat(w);
  const lines: string[] = [
    centerText(input.branchName.toUpperCase(), w),
    centerText(input.isReprint ? `*** KOT REPRINT (${input.kotNumber}) ***` : `KOT: ${input.kotNumber} (Round ${input.roundNumber})`, w),
    sep,
    padLine(`Order: ${input.orderNumber}`, input.tableNumber ? `Table: ${input.tableNumber}` : input.serviceType, w),
    padLine(`Waiter: ${input.waiterName ?? 'Desk'}`, formatIstDisplay(input.firedAt), w),
    sep,
  ];
  for (const item of input.items) {
    lines.push(`${item.quantity} x ${item.dishName} (${item.portionName})`);
    if (item.note && item.note.trim()) {
      lines.push(`   NOTE: ${item.note.trim()}`);
    }
  }
  lines.push(sep);
  return lines.join('\n');
}

export function formatBillReceiptText(input: {
  tradingName: string;
  tagline?: string | null;
  address?: string | null;
  phone?: string | null;
  gstin?: string | null;
  footerMessage?: string | null;
  billNumber: string | null;
  isSaved: boolean;
  tableNumber?: string | null;
  orderNumber: string;
  generatedAt: string;
  paperWidthMm: number;
  items: Array<{ dishName: string; portionName: string; quantity: number; unitPrice: number; total: number }>;
  subtotal: number;
  discountAmount: number;
  cgstAmount: number;
  sgstAmount: number;
  roundingAdjustment: number;
  grandTotal: number;
}): string {
  const w = getColsForPaperWidth(input.paperWidthMm);
  const eq = '='.repeat(w);
  const dash = '-'.repeat(w);
  const lines: string[] = [centerText(input.tradingName, w)];
  if (input.tagline) lines.push(centerText(input.tagline, w));
  if (input.address) lines.push(centerText(input.address, w));
  if (input.phone) lines.push(centerText(`Ph: ${input.phone}`, w));
  if (input.gstin) lines.push(centerText(`GSTIN: ${input.gstin}`, w));
  lines.push(eq);
  lines.push(padLine('Bill No:', input.billNumber ?? 'DRAFT (UNNUMBERED)', w));
  if (input.tableNumber) lines.push(padLine('Table:', input.tableNumber, w));
  lines.push(padLine('Order:', input.orderNumber, w));
  lines.push(padLine('Time:', formatIstDisplay(input.generatedAt), w));
  lines.push(dash);
  lines.push(padLine('ITEM', 'TOTAL', w));
  lines.push(dash);

  for (const item of input.items) {
    const label = `${item.quantity} x ${item.dishName} (${item.portionName})`;
    const totalStr = formatInr(item.total);
    if (label.length + 1 + totalStr.length <= w) {
      lines.push(padLine(label, totalStr, w));
      lines.push(`  @ ${formatInr(item.unitPrice)}`);
    } else {
      lines.push(`${item.dishName} (${item.portionName})`.slice(0, w));
      lines.push(padLine(`  ${item.quantity} x ${formatInr(item.unitPrice)}`, totalStr, w));
    }
  }

  lines.push(dash);
  lines.push(padLine('Subtotal', formatInr(input.subtotal), w));
  if (input.discountAmount > 0) {
    lines.push(padLine('Discount', `-${formatInr(input.discountAmount)}`, w));
  }
  if (input.cgstAmount > 0) lines.push(padLine('CGST', formatInr(input.cgstAmount), w));
  if (input.sgstAmount > 0) lines.push(padLine('SGST', formatInr(input.sgstAmount), w));
  if (input.roundingAdjustment !== 0) {
    lines.push(padLine('Rounding', formatInr(input.roundingAdjustment), w));
  }
  lines.push(dash);
  lines.push(padLine('GRAND TOTAL', formatInr(input.grandTotal), w));
  lines.push(eq);
  if (input.footerMessage) lines.push(centerText(input.footerMessage, w));
  return lines.join('\n');
}

export class PrintingService {
  private readonly workerId = `worker-${randomUUID().slice(0, 8)}`;
  private timer: NodeJS.Timeout | null = null;
  private isProcessing = false;

  constructor(
    private readonly db: SqliteDb,
    private readonly realtime: RealtimeHub,
    private readonly logger: FastifyBaseLogger
  ) {}

  startWorker(intervalMs = 1500): void {
    if (this.timer) return;
    this.timer = setInterval(() => {
      void this.processQueueTick();
    }, intervalMs);
  }

  stopWorker(): void {
    if (this.timer) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }

  async discoverUsbPrinters(): Promise<DiscoveredUsbPrinter[]> {
    const discovered: DiscoveredUsbPrinter[] = [];
    const seen = new Set<string>();

    const useWindowsSpooler = process.platform === 'win32' || isWsl();
    if (useWindowsSpooler) {
      try {
        const stdout = await runPowerShell(
          'Get-Printer | Select-Object Name,PortName,PrinterStatus,DriverName | ConvertTo-Json -Compress',
          10_000
        );
        const parsed = JSON.parse(stdout || '[]');
        const list = Array.isArray(parsed) ? parsed : [parsed];
        const winPrinters: Array<{ item: DiscoveredUsbPrinter; isVirtual: boolean; isUsb: boolean }> = [];
        for (const p of list) {
          if (!p?.Name) continue;
          const name = String(p.Name);
          if (seen.has(name)) continue;
          seen.add(name);
          const port = String(p.PortName ?? 'Windows Spooler');
          const driver = p.DriverName ? String(p.DriverName) : '';
          const source = driver ? `${port} · ${driver}` : port;
          winPrinters.push({
            item: {
              identifier: name,
              name,
              source,
              status: mapWindowsPrinterStatus(p.PrinterStatus),
            },
            isVirtual: isVirtualWindowsPort(port),
            isUsb: port.toUpperCase().startsWith('USB'),
          });
        }
        // Sort real USB printers first, then other physical ports, then virtual printers (PDF/OneNote)
        winPrinters.sort((a, b) => {
          if (a.isUsb !== b.isUsb) return a.isUsb ? -1 : 1;
          if (a.isVirtual !== b.isVirtual) return a.isVirtual ? 1 : -1;
          return a.item.name.localeCompare(b.item.name);
        });
        for (const wp of winPrinters) {
          discovered.push(wp.item);
        }
      } catch (err) {
        this.logger.debug({ err }, 'Windows printer discovery returned no printers');
      }
      if (process.platform === 'win32') {
        return discovered;
      }
    }

    // Linux CUPS / lpstat discovery
    try {
      const { stdout } = await execFileAsync('lpstat', ['-p']);
      for (const line of stdout.split('\n')) {
        const m = line.match(/^printer\s+(\S+)\s+(.*)$/i);
        if (m && !seen.has(m[1])) {
          seen.add(m[1]);
          discovered.push({
            identifier: m[1],
            name: m[1],
            source: 'CUPS',
            status: m[2].includes('disabled') ? 'OFFLINE' : 'ONLINE',
          });
        }
      }
    } catch {
      // lpstat unavailable
    }

    // Also inspect /dev/usb/lp* if present
    try {
      const { stdout } = await execFileAsync('ls', ['/dev/usb']);
      for (const dev of stdout.split(/\s+/).filter((d) => d.startsWith('lp'))) {
        const devPath = `/dev/usb/${dev}`;
        if (!seen.has(devPath)) {
          seen.add(devPath);
          discovered.push({
            identifier: devPath,
            name: `USB Thermal (${dev})`,
            source: 'USB Device Node',
            status: 'ONLINE',
          });
        }
      }
    } catch {
      // no /dev/usb/lp*
    }

    return discovered;
  }

  async testTcpConnection(ip: string, port = 9100, timeoutMs = 2500): Promise<{ ok: boolean; error?: string }> {
    return new Promise((resolve) => {
      const socket = new net.Socket();
      let settled = false;
      const done = (ok: boolean, error?: string) => {
        if (settled) return;
        settled = true;
        socket.destroy();
        resolve({ ok, error });
      };
      socket.setTimeout(timeoutMs);
      socket.once('connect', () => done(true));
      socket.once('timeout', () => done(false, `Connection timed out after ${timeoutMs}ms`));
      socket.once('error', (err) => done(false, err.message));
      socket.connect(port, ip);
    });
  }

  private async sendToTcpPrinter(ip: string, port: number, payload: Buffer): Promise<void> {
    return new Promise((resolve, reject) => {
      const socket = new net.Socket();
      let finished = false;
      const fail = (err: Error) => {
        if (finished) return;
        finished = true;
        socket.destroy();
        reject(err);
      };
      socket.setTimeout(3500);
      socket.once('timeout', () => fail(new Error(`Printer ${ip}:${port} timed out`)));
      socket.once('error', (err) => fail(err));
      socket.connect(port, ip, () => {
        socket.write(payload, (writeErr) => {
          if (writeErr) {
            fail(writeErr);
            return;
          }
          socket.end(() => {
            if (!finished) {
              finished = true;
              resolve();
            }
          });
        });
      });
    });
  }

  private async sendToUsbPrinter(identifier: string, textPayload: string, paperWidthMm = 80): Promise<void> {
    if (identifier.startsWith('/dev/')) {
      const fsPromises = await import('node:fs/promises');
      const buf = buildEscPosPayload(textPayload.split('\n'));
      await fsPromises.writeFile(identifier, buf);
      return;
    }

    if (process.platform === 'win32' || isWsl()) {
      const b64 = Buffer.from(textPayload, 'utf8').toString('base64');
      const safeName = identifier.replace(/'/g, "''");
      const safeMm = Math.max(40, Math.min(210, Number(paperWidthMm) || 80));
      const targetCols = getColsForPaperWidth(safeMm);
      // Use System.Drawing.Printing.PrintDocument respecting the driver's real PrintableArea,
      // generous left & right padding, exact font fitting measured on the printer Graphics object,
      // full bottom feed, and multi-page continuation so bills are NEVER clipped horizontally or vertically.
      const psCmd = [
        `$ErrorActionPreference = 'Stop'`,
        `$text = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String('${b64}')) -replace "\`r\`n", "\`n" -replace "\`r", "\`n"`,
        `$text = $text.TrimEnd("\`n")`,
        `$lines = @($text.Split("\`n"))`,
        `$printerName = '${safeName}'`,
        `$paperMm = ${safeMm}`,
        `$targetCols = ${targetCols}`,
        `try {`,
        `  Add-Type -AssemblyName System.Drawing`,
        `  $doc = New-Object System.Drawing.Printing.PrintDocument`,
        `  $doc.PrinterSettings.PrinterName = $printerName`,
        `  if (-not $doc.PrinterSettings.IsValid) { throw "Invalid printer: $printerName" }`,
        `  $driverAreaW = [double]$doc.DefaultPageSettings.PrintableArea.Width`,
        `  $requestedW = ($paperMm / 25.4) * 100.0`,
        `  $effectiveW = if ($driverAreaW -gt 80 -and $driverAreaW -lt $requestedW) { $driverAreaW } else { $requestedW }`,
        `  # Balanced left & right margins (3.5mm on 76/80mm, 3mm on 58mm) so text stays large with clean whitespace`,
        `  $sideMarginMm = if ($paperMm -le 58) { 3.0 } else { 3.5 }`,
        `  $sideMargin = [int][Math]::Round(($sideMarginMm / 25.4) * 100.0)`,
        `  $topMargin = [int][Math]::Round((3.0 / 25.4) * 100.0)`,
        `  $bottomMargin = [int][Math]::Round((8.0 / 25.4) * 100.0)`,
        `  $drawW = [Math]::Max(80.0, $effectiveW - ($sideMargin * 2.0))`,
        `  # Use Cascadia Mono (crisp open-aperture digits so 9 never blurs into 8 on 203 DPI thermal paper)`,
        `  $installed = (New-Object System.Drawing.Text.InstalledFontCollection).Families | ForEach-Object { $_.Name }`,
        `  $fontName = 'Courier New'`,
        `  if ($installed -contains 'Cascadia Mono') { $fontName = 'Cascadia Mono' }`,
        `  elseif ($installed -contains 'Lucida Console') { $fontName = 'Lucida Console' }`,
        `  # Measure width using the longest actual line OR targetCols (whichever is wider)`,
        `  $maxLen = $targetCols`,
        `  $longestLine = '0' * $targetCols`,
        `  foreach ($ln in $lines) {`,
        `    if ($ln.Length -gt $maxLen) { $maxLen = $ln.Length; $longestLine = $ln }`,
        `  }`,
        `  $tmpBmp = New-Object System.Drawing.Bitmap(10, 10)`,
        `  $tmpG = [System.Drawing.Graphics]::FromImage($tmpBmp)`,
        `  $tmpG.PageUnit = [System.Drawing.GraphicsUnit]::Display`,
        `  $sf = [System.Drawing.StringFormat]::GenericTypographic`,
        `  $sf.FormatFlags = $sf.FormatFlags -bor [System.Drawing.StringFormatFlags]::MeasureTrailingSpaces`,
        `  $probeFont = New-Object System.Drawing.Font($fontName, 10.0, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Point)`,
        `  $measuredW = [double]$tmpG.MeasureString($longestLine, $probeFont, 10000, $sf).Width`,
        `  $fontPt = 9.5`,
        `  if ($measuredW -gt 0) { $fontPt = [Math]::Max(6.0, [Math]::Min(12.5, (10.0 * $drawW / $measuredW) * 0.97)) }`,
        `  $probeFont.Dispose()`,
        `  $font = New-Object System.Drawing.Font($fontName, [float]$fontPt, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Point)`,
        `  $boldFont = New-Object System.Drawing.Font($fontName, [float]$fontPt, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Point)`,
        `  $lineH = [double]($font.GetHeight($tmpG) * 1.24)`,
        `  $tmpG.Dispose(); $tmpBmp.Dispose()`,
        `  # Compute generous full height (+18mm feed buffer so footer always clears the cutter)`,
        `  $contentH = ($lines.Length + 3) * $lineH`,
        `  $feedBuffer = (18.0 / 25.4) * 100.0`,
        `  $pageW = [int][Math]::Round($effectiveW)`,
        `  $pageH = [int][Math]::Max(300, [Math]::Ceiling($topMargin + $contentH + $feedBuffer + $bottomMargin))`,
        `  $driverH = [int][Math]::Round($doc.DefaultPageSettings.PrintableArea.Height)`,
        `  if ($driverH -gt 300 -and $pageH -lt $driverH) {`,
        `    $doc.DefaultPageSettings.PaperSize = New-Object System.Drawing.Printing.PaperSize('ThermalReceipt', $pageW, $pageH)`,
        `  } else {`,
        `    $doc.DefaultPageSettings.PaperSize = New-Object System.Drawing.Printing.PaperSize('ThermalReceipt', $pageW, [Math]::Max($pageH, $driverH))`,
        `  }`,
        `  $doc.DefaultPageSettings.Margins = New-Object System.Drawing.Printing.Margins($sideMargin, $sideMargin, $topMargin, $bottomMargin)`,
        `  $doc.PrintController = New-Object System.Drawing.Printing.StandardPrintController`,
        `  $script:printIdx = 0`,
        `  $script:printFont = $font`,
        `  $script:printBoldFont = $boldFont`,
        `  $script:printLines = $lines`,
        `  $script:printSf = $sf`,
        `  $script:printLeft = [float]$sideMargin`,
        `  $script:printTop = [float]$topMargin`,
        `  $script:printDrawW = [float]$drawW`,
        `  $doc.add_PrintPage({ param($s, $e)`,
        `    $g = $e.Graphics`,
        `    $g.PageUnit = [System.Drawing.GraphicsUnit]::Display`,
        `    # Re-verify font fits actual visible page width in case driver overrides PaperSize`,
        `    $actualMaxW = [Math]::Max(60.0, [double]$e.PageBounds.Width - ($script:printLeft * 2.0))`,
        `    $fitFont = $script:printFont`,
        `    $fitBold = $script:printBoldFont`,
        `    $needDispose = $false`,
        `    $chkLen = 0; $chkLine = ''`,
        `    foreach ($cl in $script:printLines) { if ($cl.Length -gt $chkLen) { $chkLen = $cl.Length; $chkLine = $cl } }`,
        `    if ($chkLen -gt 0) {`,
        `      $actualLineW = [double]$g.MeasureString($chkLine, $fitFont, 10000, $script:printSf).Width`,
        `      if ($actualLineW -gt $actualMaxW) {`,
        `        $scaledPt = [float][Math]::Max(5.5, ($fitFont.SizeInPoints * $actualMaxW / $actualLineW) * 0.97)`,
        `        $fitFont = New-Object System.Drawing.Font($fitFont.FontFamily, $scaledPt, [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Point)`,
        `        $fitBold = New-Object System.Drawing.Font($fitFont.FontFamily, $scaledPt, [System.Drawing.FontStyle]::Bold, [System.Drawing.GraphicsUnit]::Point)`,
        `        $needDispose = $true`,
        `      }`,
        `    }`,
        `    $step = [float]($fitFont.GetHeight($g) * 1.24)`,
        `    $y = [float]$script:printTop`,
        `    $maxBottom = [float]($e.PageBounds.Height - $e.PageSettings.Margins.Bottom)`,
        `    while ($script:printIdx -lt $script:printLines.Length) {`,
        `      if (($y + $step) -gt $maxBottom -and $y -gt $script:printTop) {`,
        `        $e.HasMorePages = $true`,
        `        if ($needDispose) { $fitFont.Dispose(); $fitBold.Dispose() }`,
        `        return`,
        `      }`,
        `      $curLine = $script:printLines[$script:printIdx]`,
        `      $useFont = if ($script:printIdx -eq 0 -or $curLine.TrimStart().StartsWith('GRAND TOTAL') -or $curLine.TrimStart().StartsWith('KOT:')) { $fitBold } else { $fitFont }`,
        `      $g.DrawString($curLine, $useFont, [System.Drawing.Brushes]::Black, $script:printLeft, $y, $script:printSf)`,
        `      $y += $step`,
        `      $script:printIdx++`,
        `    }`,
        `    # Draw subtle blank space line at end to force printer to advance past footer before auto-cut`,
        `    $g.DrawString(' ', $fitFont, [System.Drawing.Brushes]::Black, $script:printLeft, ($y + ($step * 2)), $script:printSf)`,
        `    if ($needDispose) { $fitFont.Dispose(); $fitBold.Dispose() }`,
        `    $e.HasMorePages = $false`,
        `  })`,
        `  $doc.Print()`,
        `  $font.Dispose(); $boldFont.Dispose(); $sf.Dispose(); $doc.Dispose()`,
        `} catch {`,
        `  if ($_.Exception.Message -like 'Invalid printer:*') { throw }`,
        `  $text | Out-Printer -Name $printerName -ErrorAction Stop`,
        `}`,
      ].join('\n');
      await runPowerShell(psCmd, 20_000, true);
      return;
    }

    // Linux CUPS lp command
    await new Promise<void>((resolve, reject) => {
      const child = execFile('lp', ['-d', identifier], (err) => {
        if (err) reject(err);
        else resolve();
      });
      child.stdin?.end(textPayload);
    });
  }

  resolveKotPrinterId(
    branchId: string,
    dishKotPrinterId: string | null,
    categoryId: string,
    sectionId: string | null
  ): string | null {
    if (dishKotPrinterId) {
      const p = this.db
        .prepare("SELECT id FROM printers WHERE id = ? AND branch_id = ? AND is_active = 1 AND deleted_at IS NULL AND role IN ('KOT_ONLY','KOT_AND_BILL')")
        .get(dishKotPrinterId, branchId) as { id: string } | undefined;
      if (p) return p.id;
    }

    const catPrinter = this.db
      .prepare(
        `SELECT p.id FROM printer_categories pc
         JOIN printers p ON p.id = pc.printer_id
         WHERE pc.category_id = ? AND p.branch_id = ? AND p.is_active = 1 AND p.deleted_at IS NULL
           AND p.role IN ('KOT_ONLY','KOT_AND_BILL')
         ORDER BY p.priority ASC LIMIT 1`
      )
      .get(categoryId, branchId) as { id: string } | undefined;
    if (catPrinter) return catPrinter.id;

    if (sectionId) {
      const secPrinter = this.db
        .prepare(
          `SELECT p.id FROM printer_sections ps
           JOIN printers p ON p.id = ps.printer_id
           WHERE ps.section_id = ? AND p.branch_id = ? AND p.is_active = 1 AND p.deleted_at IS NULL
             AND p.role IN ('KOT_ONLY','KOT_AND_BILL')
           ORDER BY p.priority ASC LIMIT 1`
        )
        .get(sectionId, branchId) as { id: string } | undefined;
      if (secPrinter) return secPrinter.id;
    }

    const defPrinter = this.db
      .prepare(
        "SELECT id FROM printers WHERE branch_id = ? AND is_default_kot = 1 AND is_active = 1 AND deleted_at IS NULL LIMIT 1"
      )
      .get(branchId) as { id: string } | undefined;
    return defPrinter?.id ?? null;
  }

  resolveBillPrinterId(branchId: string, sectionId: string | null): string | null {
    if (sectionId) {
      const secPrinter = this.db
        .prepare(
          `SELECT p.id FROM printer_sections ps
           JOIN printers p ON p.id = ps.printer_id
           WHERE ps.section_id = ? AND p.branch_id = ? AND p.is_active = 1 AND p.deleted_at IS NULL
             AND p.role IN ('RECEIPT_ONLY','KOT_AND_BILL')
           ORDER BY p.priority ASC LIMIT 1`
        )
        .get(sectionId, branchId) as { id: string } | undefined;
      if (secPrinter) return secPrinter.id;
    }

    const defPrinter = this.db
      .prepare(
        "SELECT id FROM printers WHERE branch_id = ? AND is_default_bill = 1 AND is_active = 1 AND deleted_at IS NULL LIMIT 1"
      )
      .get(branchId) as { id: string } | undefined;
    return defPrinter?.id ?? null;
  }

  enqueuePrintJob(input: {
    branchId: string;
    printerId: string | null;
    jobType: 'KOT' | 'BILL' | 'TEST';
    refId?: string | null;
    payload: string;
    requestedBy?: string | null;
    isReprint?: boolean;
    reprintOfJobId?: string | null;
  }): string {
    const id = randomUUID();
    const ts = nowIso();
    this.db
      .prepare(
        `INSERT INTO print_jobs
          (id, branch_id, printer_id, job_type, ref_id, payload, status, attempts, is_reprint, reprint_of_job_id, requested_by, created_at, updated_at)
         VALUES (?, ?, ?, ?, ?, ?, 'QUEUED', 0, ?, ?, ?, ?, ?)`
      )
      .run(
        id,
        input.branchId,
        input.printerId,
        input.jobType,
        input.refId ?? null,
        input.payload,
        input.isReprint ? 1 : 0,
        input.reprintOfJobId ?? null,
        input.requestedBy ?? null,
        ts,
        ts
      );
    return id;
  }

  async processQueueTick(): Promise<void> {
    if (this.isProcessing) return;
    this.isProcessing = true;
    try {
      const now = nowIso();
      // Reclaim any stuck PRINTING jobs older than 30 seconds
      const staleCutoff = new Date(Date.now() - 30_000).toISOString();
      this.db
        .prepare("UPDATE print_jobs SET status = 'QUEUED', locked_at = NULL, locked_by = NULL WHERE status = 'PRINTING' AND locked_at < ?")
        .run(staleCutoff);

      const candidates = this.db
        .prepare(
          `SELECT * FROM print_jobs
           WHERE status = 'QUEUED' AND (next_attempt_at IS NULL OR next_attempt_at <= ?)
           ORDER BY created_at ASC LIMIT 10`
        )
        .all(now) as Array<{
        id: string;
        branch_id: string;
        printer_id: string | null;
        job_type: 'KOT' | 'BILL' | 'TEST';
        ref_id: string | null;
        payload: string | null;
        attempts: number;
      }>;

      for (const job of candidates) {
        await this.processSingleJob(job);
      }
    } catch (err) {
      this.logger.error({ err }, 'print queue worker tick error');
    } finally {
      this.isProcessing = false;
    }
  }

  private async processSingleJob(job: {
    id: string;
    branch_id: string;
    printer_id: string | null;
    job_type: 'KOT' | 'BILL' | 'TEST';
    ref_id: string | null;
    payload: string | null;
    attempts: number;
  }): Promise<void> {
    const claimTs = nowIso();

    if (!job.printer_id) {
      // No printer configured: move to FAILED so user sees it clearly in Print Queue and can retry after configuring a printer
      withTransaction(this.db, () => {
        this.db
          .prepare(
            "UPDATE print_jobs SET status = 'FAILED', attempts = attempts + 1, last_error = 'No printer configured for this route', updated_at = ? WHERE id = ?"
          )
          .run(claimTs, job.id);
        if (job.job_type === 'KOT' && job.ref_id) {
          this.db
            .prepare("UPDATE kots SET print_status = 'FAILED', print_attempts = print_attempts + 1, print_error = 'No printer configured', updated_at = ? WHERE id = ?")
            .run(claimTs, job.ref_id);
        } else if (job.job_type === 'BILL' && job.ref_id) {
          this.db
            .prepare("UPDATE bills SET print_status = 'FAILED', print_attempts = print_attempts + 1, updated_at = ? WHERE id = ?")
            .run(claimTs, job.ref_id);
        }
      });
      this.realtime.emitBranch(job.branch_id, 'kot:print_result', { jobId: job.id, status: 'FAILED' });
      return;
    }

    // Ensure ux_print_jobs_one_printing constraint respected
    const claimed = this.db
      .prepare(
        `UPDATE print_jobs
         SET status = 'PRINTING', locked_at = ?, locked_by = ?, updated_at = ?
         WHERE id = ? AND status = 'QUEUED'
           AND NOT EXISTS (SELECT 1 FROM print_jobs pj2 WHERE pj2.printer_id = print_jobs.printer_id AND pj2.status = 'PRINTING')`
      )
      .run(claimTs, this.workerId, claimTs, job.id);

    if (claimed.changes === 0) return;

    const printer = this.db
      .prepare('SELECT * FROM printers WHERE id = ? AND deleted_at IS NULL')
      .get(job.printer_id) as PrinterRecord | undefined;

    const attemptNumber = job.attempts + 1;
    let errorMessage: string | null = null;

    try {
      if (!printer || !printer.is_active) {
        throw new Error('Target printer is inactive or deleted');
      }
      const text = job.payload ?? '';
      if (printer.connection_type === 'LAN') {
        if (!printer.ip_address) throw new Error('LAN printer missing IP address');
        const escpos = buildEscPosPayload(text.split('\n'));
        await this.sendToTcpPrinter(printer.ip_address, printer.port ?? 9100, escpos);
      } else {
        if (!printer.usb_identifier) throw new Error('USB printer missing device identifier');
        await this.sendToUsbPrinter(printer.usb_identifier, text, printer.paper_width_mm);
      }
    } catch (err) {
      errorMessage = err instanceof Error ? err.message : String(err);
    }

    const doneTs = nowIso();
    if (!errorMessage) {
      withTransaction(this.db, () => {
        this.db
          .prepare(
            "UPDATE print_jobs SET status = 'PRINTED', attempts = ?, locked_at = NULL, locked_by = NULL, last_error = NULL, printed_at = ?, updated_at = ? WHERE id = ?"
          )
          .run(attemptNumber, doneTs, doneTs, job.id);
        this.db
          .prepare("UPDATE printers SET status = 'ONLINE', last_checked_at = ?, updated_at = ? WHERE id = ?")
          .run(doneTs, doneTs, job.printer_id);

        if (job.job_type === 'KOT' && job.ref_id) {
          this.db
            .prepare("UPDATE kots SET print_status = 'PRINTED', print_attempts = ?, print_error = NULL, printed_at = ?, updated_at = ? WHERE id = ?")
            .run(attemptNumber, doneTs, doneTs, job.ref_id);
        } else if (job.job_type === 'BILL' && job.ref_id) {
          this.db
            .prepare("UPDATE bills SET print_status = 'PRINTED', print_attempts = ?, printed_at = ?, updated_at = ? WHERE id = ?")
            .run(attemptNumber, doneTs, doneTs, job.ref_id);
        }
      });
      this.realtime.emitBranch(job.branch_id, 'kot:print_result', {
        jobId: job.id,
        jobType: job.job_type,
        refId: job.ref_id,
        status: 'PRINTED',
      });
    } else {
      // Retry policy: terminal at 3 attempts (backoff 2s then 8s)
      const isTerminal = attemptNumber >= 3;
      const delayMs = attemptNumber === 1 ? 2000 : 8000;
      const nextAttemptAt = isTerminal ? null : new Date(Date.now() + delayMs).toISOString();
      const nextStatus = isTerminal ? 'FAILED' : 'QUEUED';

      withTransaction(this.db, () => {
        this.db
          .prepare(
            'UPDATE print_jobs SET status = ?, attempts = ?, next_attempt_at = ?, locked_at = NULL, locked_by = NULL, last_error = ?, updated_at = ? WHERE id = ?'
          )
          .run(nextStatus, attemptNumber, nextAttemptAt, errorMessage, doneTs, job.id);
        this.db
          .prepare("UPDATE printers SET status = 'OFFLINE', last_checked_at = ?, updated_at = ? WHERE id = ?")
          .run(doneTs, doneTs, job.printer_id);

        if (isTerminal) {
          if (job.job_type === 'KOT' && job.ref_id) {
            this.db
              .prepare("UPDATE kots SET print_status = 'FAILED', print_attempts = ?, print_error = ?, updated_at = ? WHERE id = ?")
              .run(attemptNumber, errorMessage, doneTs, job.ref_id);
          } else if (job.job_type === 'BILL' && job.ref_id) {
            this.db
              .prepare("UPDATE bills SET print_status = 'FAILED', print_attempts = ?, updated_at = ? WHERE id = ?")
              .run(attemptNumber, doneTs, job.ref_id);
          }
        }
      });

      this.realtime.emitBranch(job.branch_id, 'kot:print_result', {
        jobId: job.id,
        jobType: job.job_type,
        refId: job.ref_id,
        status: nextStatus,
        error: errorMessage,
      });
    }
  }
}
