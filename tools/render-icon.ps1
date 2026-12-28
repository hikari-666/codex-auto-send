# Render transparent project-owned PNG and ICO assets from the same embedded WPF vector.
# No window is created or shown; run in Windows PowerShell -STA.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Xaml
$root = Join-Path (Split-Path -Parent $PSScriptRoot) 'assets'
$resources = [Windows.Markup.XamlReader]::Parse([IO.File]::ReadAllText((Join-Path $root 'sender-icon.xaml')))
$icon = $resources['SenderIcon'].Clone()
$logoStream = [IO.File]::OpenRead((Join-Path $root 'codex-mark.png'))
try { $logo = [Windows.Media.Imaging.BitmapFrame]::Create($logoStream,'PreservePixelFormat','OnLoad') }
finally { $logoStream.Dispose() }
foreach ($drawing in $icon.Drawing.Children) {
    if ($drawing -is [Windows.Media.ImageDrawing]) { $drawing.ImageSource = $logo }
}
function Render-Icon([int]$Size) {
    $visual = [Windows.Media.DrawingVisual]::new()
    $drawing = $visual.RenderOpen()
    try { $drawing.DrawImage($icon,[Windows.Rect]::new(0,0,$Size,$Size)) }
    finally { $drawing.Close() }
    $bitmap = [Windows.Media.Imaging.RenderTargetBitmap]::new($Size,$Size,96,96,[Windows.Media.PixelFormats]::Pbgra32)
    $bitmap.Render($visual)
    $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
    $stream = [IO.MemoryStream]::new()
    try { $encoder.Save($stream); return ,$stream.ToArray() } finally { $stream.Dispose() }
}
[IO.File]::WriteAllBytes((Join-Path $root 'codex-auto-send.png'),(Render-Icon 512))
$sizes = @(16,24,32,48,64,128,256)
$frames = @($sizes | ForEach-Object { ,(Render-Icon $_) })
$ico = [IO.File]::Create((Join-Path $root 'codex-auto-send.ico'))
$writer = [IO.BinaryWriter]::new($ico)
try {
    $writer.Write([uint16]0); $writer.Write([uint16]1); $writer.Write([uint16]$sizes.Count)
    $offset = 6 + 16 * $sizes.Count
    for ($i=0; $i -lt $sizes.Count; $i++) {
        $dim = if ($sizes[$i] -eq 256) { 0 } else { $sizes[$i] }
        $writer.Write([byte]$dim); $writer.Write([byte]$dim)
        $writer.Write([byte]0); $writer.Write([byte]0)
        $writer.Write([uint16]1); $writer.Write([uint16]32)
        $writer.Write([uint32]$frames[$i].Length); $writer.Write([uint32]$offset)
        $offset += $frames[$i].Length
    }
    foreach ($frame in $frames) { $writer.Write([byte[]]$frame) }
} finally { $writer.Dispose() }
