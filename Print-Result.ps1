<#!
.SYNOPSIS
  Print objects in a fixed-width table.
.DESCRIPTION
  Renders an array (or pipeline) of PSCustomObject into a plain text, fixed-width table.
.PARAMETER InputObject
  Objects to render (pipeline supported).
.PARAMETER Properties
  Ordered list of property names to include. If omitted, uses the first object's properties.
.PARAMETER MaxWidth
  Optional max width per column (default 40).
.PARAMETER TruncateWith
  String used when truncating (default '…').
.EXAMPLE
  $items | Show-FixedTable -Properties Name,StartMode,DelayedAuto,Note
#>
[CmdletBinding()]
param(
  [Parameter(ValueFromPipeline=$true)]
  [object[]]$InputObject,
  [string[]]$Properties,
  [int]$MaxWidth = 40,
  [string]$TruncateWith = '…'
)

begin {
  $buffer = New-Object System.Collections.Generic.List[object]
}
process {
  if ($null -ne $InputObject) { $buffer.AddRange($InputObject) }
}
end {
  if ($buffer.Count -eq 0) { return }

  # Determine properties
  if (-not $Properties -or $Properties.Count -eq 0) {
    $first = $buffer[0]
    $Properties = @()
    foreach ($p in ($first | Get-Member -MemberType NoteProperty,AliasProperty,Property | Select-Object -ExpandProperty Name)) {
      $Properties += $p
    }
  }

  # Compute widths
  $widths = @{}
  foreach ($p in $Properties) {
    $max = [Math]::Max( ($p.ToString()).Length, 0)
    foreach ($row in $buffer) {
      $v = $row.$p
      $s = if ($null -eq $v) { '' } else { [string]$v }
      if ($s.Length -gt $max) { $max = $s.Length }
    }
    if ($max -gt $MaxWidth) { $max = $MaxWidth }
    $widths[$p] = $max
  }

  function Trunc([string]$s, [int]$w) {
    if ($null -eq $s) { return ''.PadRight($w) }
    if ($s.Length -le $w) { return $s.PadRight($w) }
    $tw = [Math]::Max(1, $w - $TruncateWith.Length)
    return ($s.Substring(0, $tw) + $TruncateWith).PadRight($w)
  }

  # Header
  $header = ($Properties | ForEach-Object { Trunc $_ $widths[$_] }) -join '  '
  $sep    = ($Properties | ForEach-Object { ('-' * $widths[$_]) }) -join '  '
  Write-Host $header -ForegroundColor Cyan
  Write-Host $sep -ForegroundColor DarkCyan

  # Rows
  foreach ($row in $buffer) {
    $cols = @()
    foreach ($p in $Properties) {
      $val = $row.$p
      $cols += Trunc ([string]$val) $widths[$p]
    }
    Write-Host ($cols -join '  ')
  }
}
