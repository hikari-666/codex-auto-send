function Show-SenderWindow([string]$PreviewPath = '') {
    $logPath = $log
    $runIdentifier = $runId
    $log = $logPath
    $runId = $runIdentifier
    $state = @{
        Phase = 'Loading'; ExitCode = 0; Target = $null; Total = 1; Defaults = $null; UserEdited = $false
        QuotaWorker = $null; QuotaRunspace = $null; QuotaAsync = $null
        CreateDefault = (Get-Item Function:\Get-DefaultSchedule).ScriptBlock
        Binding = $null; Worker = $null; Runspace = $null; Async = $null; InformationCount = 0
        ResolveTarget = (Get-Item Function:\Resolve-Target).ScriptBlock
        WriteLog = (Get-Item Function:\Log).ScriptBlock.GetNewClosure()
    }
    $timer = $null
    try {
        if (-not $PreviewPath) {
            # Query while WPF loads, rather than adding network latency after first render.
            $quotaDefinitions = foreach ($name in @('Get-CodexCliPath', 'Read-QuotaRpcResult', 'Read-CodexRateLimits', 'Select-QuotaWindow', 'Read-LocalQuotaTail', 'Select-LocalQuota', 'Resolve-CodexHome', 'Get-LocalCodexQuota', 'Get-CodexQuota')) {
                'function ' + $name + ' {' + [Environment]::NewLine + (Get-Item -LiteralPath ('Function:\' + $name)).Definition + [Environment]::NewLine + '}'
            }
            $quotaScript = '$ErrorActionPreference = ''Stop''' + [Environment]::NewLine + ($quotaDefinitions -join [Environment]::NewLine) + [Environment]::NewLine + 'Get-CodexQuota'
            try {
                $state.QuotaRunspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
                $state.QuotaRunspace.ApartmentState = [Threading.ApartmentState]::MTA
                $state.QuotaRunspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
                $state.QuotaRunspace.Open()
                $state.QuotaWorker = [PowerShell]::Create()
                $state.QuotaWorker.Runspace = $state.QuotaRunspace
                [void]$state.QuotaWorker.AddScript($quotaScript)
                $state.QuotaAsync = $state.QuotaWorker.BeginInvoke()
            } catch {
                if ($state.QuotaWorker) { $state.QuotaWorker.Dispose(); $state.QuotaWorker = $null }
                if ($state.QuotaRunspace) { $state.QuotaRunspace.Dispose(); $state.QuotaRunspace = $null }
            }
        }
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
        [xml]$markup = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Codex 定时发送" Width="680" Height="690" MinWidth="620" MinHeight="640"
        WindowStartupLocation="CenterScreen" Background="#10141E" Foreground="#F0F3FA"
        FontFamily="Microsoft YaHei UI, Segoe UI Emoji" FontSize="14">
  <Window.Resources>
    <!-- SenderIcon resource inserted by build-sender.ps1. -->
    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="#EEF2FA"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Height" Value="44"/>
      <Setter Property="Padding" Value="20,0"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="#EEF2FA"/>
      <Setter Property="Background" Value="#252D3E"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Surface" Background="{TemplateBinding Background}" CornerRadius="9">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Surface" Property="Opacity" Value="0.86"/></Trigger>
              <Trigger Property="IsEnabled" Value="False"><Setter TargetName="Surface" Property="Opacity" Value="0.4"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Surface" Property="BorderBrush" Value="#FFFFFF"/><Setter TargetName="Surface" Property="BorderThickness" Value="2"/></Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="#1B2231"/>
      <Setter Property="Foreground" Value="#FFFFFF"/>
      <Setter Property="CaretBrush" Value="#C6B6FF"/>
      <Setter Property="BorderBrush" Value="#3A465F"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="14,8"/>
      <Setter Property="FontSize" Value="27"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>
  </Window.Resources>
  <ScrollViewer Background="#10141E" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
    <Grid x:Name="Canvas" Background="#10141E" Margin="28,24,28,20">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <Grid>
        <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
        <StackPanel>
          <StackPanel Orientation="Horizontal">
            <Image x:Name="AppIcon" Source="{StaticResource SenderIcon}" Width="44" Height="44" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
            <TextBlock Text="Codex 定时发送" FontSize="26" FontWeight="SemiBold" VerticalAlignment="Center"/>
          </StackPanel>
          <TextBlock Text="设好时间，让目标草稿准时出发。" Foreground="#A0ADC5" Margin="2,7,0,0"/>
        </StackPanel>
        <Border Grid.Column="1" Background="#25223C" CornerRadius="8" Padding="12,8" VerticalAlignment="Top" Margin="12,3,0,0">
          <TextBlock x:Name="MonthText" Foreground="#C6B6FF" FontSize="13"/>
        </Border>
      </Grid>
      <TextBlock Grid.Row="1" x:Name="NowText" Foreground="#8695AF" FontSize="12" Margin="2,22,0,14"/>
      <Grid Grid.Row="2">
        <Grid.ColumnDefinitions><ColumnDefinition Width="1*"/><ColumnDefinition Width="18"/><ColumnDefinition Width="1.4*"/></Grid.ColumnDefinitions>
        <StackPanel>
          <TextBlock Text="日期 · 日" Foreground="#B7C2D7" Margin="0,0,0,8"/>
          <TextBox x:Name="DayBox" Height="56" MaxLength="2" AutomationProperties.Name="日"/>
          <TextBlock Text="年月自动填写，只需输入几号" Foreground="#8695AF" FontSize="11" Margin="0,7,0,0"/>
        </StackPanel>
        <StackPanel Grid.Column="2">
          <TextBlock Text="时间 · 时:分" Foreground="#B7C2D7" Margin="0,0,0,8"/>
          <TextBox x:Name="TimeBox" Height="56" MaxLength="5" AutomationProperties.Name="时:分"/>
          <TextBlock x:Name="TimeHint" Text="读取额度刷新时间后加 1 分钟" Foreground="#8695AF" FontSize="11" Margin="0,7,0,0"/>
        </StackPanel>
      </Grid>
      <Border Grid.Row="3" Background="#1B2231" CornerRadius="10" Padding="15,12" Margin="0,20,0,0">
        <StackPanel>
          <TextBlock Text="最多 2 轮  ·  每轮之间等待 6 秒" FontWeight="SemiBold" FontSize="13"/>
          <TextBlock Text="开始时定位唯一草稿，到点切回目标聊天并复核后发送。" Foreground="#A0ADC5" FontSize="12" Margin="0,5,0,0"/>
        </StackPanel>
      </Border>
      <TextBlock Grid.Row="4" Foreground="#D4BD89" FontSize="12" Margin="2,13,0,16"
                 Text="只保留一份文字草稿，保持电脑唤醒、屏幕解锁。改稿后请重新开始。"/>
      <Border Grid.Row="5" Background="#151F29" BorderBrush="#2B4546" BorderThickness="1" CornerRadius="12" Padding="18,15">
        <StackPanel>
          <Grid>
            <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <TextBlock x:Name="StatusTitle" Text="等待设置时间" Foreground="#96DCC1" FontWeight="SemiBold" FontSize="13"/>
            <TextBlock x:Name="Countdown" Grid.Column="1" Text="00:00:00" FontSize="24" FontWeight="SemiBold" Foreground="#D1F8E9" FontFamily="Consolas"/>
          </Grid>
          <ProgressBar x:Name="Progress" Height="4" Minimum="0" Maximum="100" Value="0" Margin="0,13,0,10" Background="#283A43" Foreground="#8BD8B8" BorderThickness="0"/>
          <TextBlock x:Name="TargetText" Text="目标时间将在开始后显示" Foreground="#A7BFC0" FontSize="12"/>
          <TextBlock x:Name="StatusDetail" Text="倒计时期间，可以随时取消或关闭窗口。" Foreground="#899FA7" FontSize="11" Margin="0,6,0,0"/>
        </StackPanel>
      </Border>
      <TextBlock Grid.Row="6" x:Name="ErrorText" Text=" " MinHeight="35" Margin="2,9,0,4" Foreground="#FF9696" FontSize="12"/>
      <Grid Grid.Row="7">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="12"/><ColumnDefinition Width="128"/></Grid.ColumnDefinitions>
        <Button x:Name="StartButton" Content="开始倒计时" Background="#B8A0FF" Foreground="#171325" IsDefault="True"/>
        <Button x:Name="CancelButton" Grid.Column="2" Content="取消"/>
        <TextBlock Grid.Row="1" Grid.ColumnSpan="3" Text="一次调用后不重复补发。状态日志：%TEMP%\codex-send.log" Foreground="#70809A" FontSize="10" Margin="2,12,0,0"/>
      </Grid>
    </Grid>
  </ScrollViewer>
</Window>
'@
        $reader = [System.Xml.XmlNodeReader]::new($markup)
        $window = [System.Windows.Markup.XamlReader]::Load($reader)
        $reader.Close()
        $markStream = [IO.MemoryStream]::new([Convert]::FromBase64String('CODEX_MARK_BASE64'))
        try {
            $markImage = [System.Windows.Media.Imaging.BitmapFrame]::Create($markStream,
                [System.Windows.Media.Imaging.BitmapCreateOptions]::PreservePixelFormat,
                [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad)
        } finally { $markStream.Dispose() }
        $senderIcon = $window.Resources['SenderIcon'].Clone()
        foreach ($drawing in $senderIcon.Drawing.Children) {
            if ($drawing -is [System.Windows.Media.ImageDrawing]) { $drawing.ImageSource = $markImage }
        }
        $window.Resources['SenderIcon'] = $senderIcon
        $window.FindName('AppIcon').Source = $senderIcon
        $window.Icon = $senderIcon
        $ui = @{}
        foreach ($name in @('MonthText', 'NowText', 'DayBox', 'TimeBox', 'TimeHint', 'StatusTitle', 'Countdown', 'Progress', 'TargetText', 'StatusDetail', 'ErrorText', 'StartButton', 'CancelButton')) {
            $ui[$name] = $window.FindName($name)
        }
        $today = Get-Date
        $defaults = Get-DefaultSchedule $today
        $state.Defaults = $defaults
        $ui.MonthText.Text = $today.ToString('yyyy-MM') + ' · 自动'
        $ui.NowText.Text = '今天 ' + $today.ToString('yyyy-MM-dd  dddd') + '     现在 ' + $today.ToString('HH:mm')
        $ui.DayBox.Text = $defaults.DayText
        $ui.TimeBox.Text = $defaults.TimeText
        $ui.TimeHint.Text = '后台读取五小时 / 周额度中…'
        $ui.TargetText.Text = if ($defaults.Target) { '默认目标  ' + $defaults.Target.ToString('yyyy-MM-dd  HH:mm:ss') } else { '请填写计划发送时间' }

        $ui.StartButton.Content = '读取额度中…'
        $ui.StartButton.IsEnabled = $false
        $ui.StatusTitle.Text = '后台读取额度中'
        $ui.StatusDetail.Text = '不切换 Codex 窗口；你可以先填写，读取结果不会覆盖手动输入。'
        $ui.Progress.IsIndeterminate = $true

        if ($PreviewPath) {
            $surface = $window.Content
            $surface.Measure([System.Windows.Size]::new(680, 650))
            $surface.Arrange([System.Windows.Rect]::new(0, 0, 680, 650))
            $surface.UpdateLayout()
            $bitmap = [System.Windows.Media.Imaging.RenderTargetBitmap]::new(680, 650, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
            $bitmap.Render($surface)
            $encoder = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
            $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
            $stream = [System.IO.File]::Create($PreviewPath)
            try { $encoder.Save($stream) } finally { $stream.Dispose() }
            return 0
        }

        $window.Tag = $state
        $definitions = foreach ($name in @('Log', 'Get-SendState', 'Initialize-Automation', 'Get-CodexWindow', 'Focus-Codex', 'Read-ComposerText', 'Read-Chat', 'Get-DraftHash', 'Resolve-CodexHome', 'ConvertFrom-DraftMap', 'Get-LocalDraft', 'Open-BoundThread', 'New-DraftBinding', 'Test-DraftBinding', 'Read-UI', 'Invoke-Send')) {
            'function ' + $name + ' {' + [Environment]::NewLine + (Get-Item -LiteralPath ('Function:\' + $name)).Definition + [Environment]::NewLine + '}'
        }
        $workerScript = @'
param([string]$LogPath, [string]$RunIdentifier, [string]$Phase, $Binding, [datetime]$Target)
$ErrorActionPreference = 'Stop'
$MAX_ATTEMPTS = 2
$RETRY_SECONDS = 6
$log = $LogPath
$runId = $RunIdentifier
'@ + [Environment]::NewLine + ($definitions -join [Environment]::NewLine) + [Environment]::NewLine + @'
try {
    Initialize-Automation
    if ($Phase -eq 'Binding') {
        $draft = New-DraftBinding
        return [pscustomobject]@{ Code = 0; Message = '已绑定草稿'; Binding = $draft }
    }
    if ($Phase -ne 'Running') { throw '任务状态无效。' }
    Invoke-Send $Binding $Target
} catch {
    if ($Phase -eq 'Binding') {
        $reason = if ($_.Exception -is [Management.Automation.RuntimeException]) { $_.Exception.Message } else { '无法核对草稿，请显示目标聊天后重试。' }
        Log '未能绑定目标草稿，未开始倒计时。'
        return [pscustomobject]@{ Code = 2; Message = $reason }
    }
    Log ('异常终止：' + $_.Exception.Message)
    [pscustomobject]@{ Code = 1; Message = '执行遇到问题，已停止。' + $_.Exception.Message }
}
'@
        $state.BeginWorker = {
            $state.InformationCount = 0
            $state.Runspace = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
            $state.Runspace.ApartmentState = [Threading.ApartmentState]::STA
            $state.Runspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::ReuseThread
            $state.Runspace.Open()
            $state.Worker = [PowerShell]::Create()
            $state.Worker.Runspace = $state.Runspace
            [void]$state.Worker.AddScript($workerScript).AddArgument($logPath).AddArgument($runIdentifier).AddArgument($state.Phase).AddArgument($state.Binding).AddArgument($state.Target)
            $state.Async = $state.Worker.BeginInvoke()
        }.GetNewClosure()
        $timer = [System.Windows.Threading.DispatcherTimer]::new()
        $timer.Interval = [timespan]::FromMilliseconds(50)
        $state.ApplyQuota = {
            param($Quota)
            $readAt = Get-Date
            $state.Defaults = & $state.CreateDefault $readAt $Quota
            $ui.MonthText.Text = $readAt.ToString('yyyy-MM') + ' · 自动'
            $ui.NowText.Text = '今天 ' + $readAt.ToString('yyyy-MM-dd  dddd') + '     现在 ' + $readAt.ToString('HH:mm')
            $state.Phase = 'Idle'
            $ui.TimeHint.Text = $state.Defaults.Message
            if (-not $state.UserEdited) {
                $ui.DayBox.Text = $state.Defaults.DayText
                $ui.TimeBox.Text = $state.Defaults.TimeText
            }
            $ui.TargetText.Text = if ($state.UserEdited) { '已保留你填写的时间，请核对后开始。' }
                                 elseif ($state.Defaults.Target) { '默认目标  ' + $state.Defaults.Target.ToString('yyyy-MM-dd  HH:mm:ss') }
                                 else { '请填写计划发送时间' }
            $ui.StatusTitle.Text = '等待设置时间'
            $ui.StatusDetail.Text = if ($Quota.Source -eq 'Local') { '已从本机近期额度事件读取；确认时间后即可开始。' } elseif ($Quota) { '额度已在后台读取；确认时间后即可开始。' } else { '未能读取额度，可手动填写时间后开始。' }
            $timer.Interval = [timespan]::FromMilliseconds(150)
            $ui.Progress.IsIndeterminate = $false
            $ui.Progress.Value = 0
            $ui.StartButton.Content = '开始倒计时'
            $ui.StartButton.IsEnabled = $true
        }.GetNewClosure()
        foreach ($box in @($ui.DayBox, $ui.TimeBox)) {
            $box.Add_TextChanged({
                if ($state.Phase -eq 'Loading') { $state.UserEdited = $true }
            }.GetNewClosure())
        }
        $state.Finish = {
            param([int]$Code, [string]$Message, [bool]$Invoked = $false)
            $state.ExitCode = $Code
            $state.Phase = 'Done'
            $state.Binding = $null
            $ui.Progress.IsIndeterminate = $false
            $ui.Progress.Value = 100
            $ui.Countdown.Text = ''
            $complete = ($Code -eq 0 -or $Invoked)
            $ui.StatusTitle.Text = if ($complete) { '✓  本次任务已结束' } else { '本次任务已停止' }
            $ui.StatusTitle.Foreground = if ($complete) { '#96DCC1' } else { '#E2BF80' }
            $ui.StatusDetail.Text = if ($Invoked) { '发送操作已执行，本次任务已结束。' } else { $Message }
            $ui.StatusDetail.Foreground = '#D2DCE7'
            $ui.StartButton.Content = '关闭窗口'
            $ui.StartButton.IsEnabled = $true
            $ui.CancelButton.Visibility = [System.Windows.Visibility]::Collapsed
            [System.Windows.Controls.Grid]::SetColumnSpan($ui.StartButton, 3)
            & $state.WriteLog ('结束：Code=' + $Code + '；' + $Message)
            $timer.Stop()
        }.GetNewClosure()

        $ui.StartButton.Add_Click({
            if ($state.Phase -eq 'Done') { $window.Close(); return }
            if ($state.Phase -eq 'Waiting') {
                $state.Phase = 'Idle'
                $state.Target = $null
                $state.Binding = $null
                $ui.DayBox.IsEnabled = $true
                $ui.TimeBox.IsEnabled = $true
                $ui.StartButton.Content = '开始倒计时'
                $ui.Progress.Value = 0
                $ui.Countdown.Text = '00:00:00'
                $ui.StatusTitle.Text = '重新填写时间'
                $ui.TargetText.Text = '原计划已撤销，请修改后重新开始。'
                $ui.StatusDetail.Text = '输入值已保留；未重新开始前不会发送。'
                $ui.ErrorText.Text = ' '
                & $state.WriteLog '原倒计时已撤销，返回填写。'
                $ui.TimeBox.Focus() | Out-Null
                return
            }
            if ($state.Phase -ne 'Idle') { return }
            $ui.ErrorText.Text = ' '
            try {
                $schedule = & $state.ResolveTarget $ui.DayBox.Text $ui.TimeBox.Text (Get-Date) $state.Defaults
                if ($schedule.NeedsTomorrow) {
                    $answer = [System.Windows.MessageBox]::Show($window,
                        ('今天该时刻已过。改为明天 {0:yyyy-MM-dd HH:mm}？' -f $schedule.Target),
                        '确认日期', [System.Windows.MessageBoxButton]::YesNo,
                        [System.Windows.MessageBoxImage]::Question, [System.Windows.MessageBoxResult]::Yes)
                    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
                }
                $state.Target = $schedule.Target
                $state.Phase = 'Binding'
                $ui.DayBox.IsEnabled = $false
                $ui.TimeBox.IsEnabled = $false
                $ui.StartButton.IsEnabled = $false
                $ui.StartButton.Content = '核对草稿中…'
                $ui.StatusTitle.Text = '正在核对目标聊天'
                $ui.StatusDetail.Text = '只读检查，不切换窗口，不发送消息。'
                $ui.Progress.IsIndeterminate = $true
                & $state.BeginWorker
            } catch {
                if ($state.Phase -eq 'Binding') {
                    & $state.Finish 2 '无法开始草稿检查，请关闭后重新设置。'
                } else { $ui.ErrorText.Text = $_.Exception.Message }
            }
        }.GetNewClosure())
        $ui.CancelButton.Add_Click({
            if ($state.Phase -ne 'Running') { $window.Close() }
        }.GetNewClosure())
        $window.Add_Closing({
            param($sender, $eventArgs)
            if ($state.Phase -eq 'Running') {
                $eventArgs.Cancel = $true
                $ui.StatusDetail.Text = '正在确认发送结果，请稍候；完成后即可关闭。'
                return
            }
            if ($state.Phase -eq 'Waiting') { & $state.WriteLog '计划已取消，本次未发送。' }
            $timer.Stop()
        }.GetNewClosure())
        $timer.Add_Tick({
            try {
                if ($state.Phase -eq 'Loading' -and $state.QuotaAsync -and $state.QuotaAsync.IsCompleted) {
                    try {
                        $results = @($state.QuotaWorker.EndInvoke($state.QuotaAsync))
                        $quotaResult = @($results | Where-Object { $null -ne $_.ResetAt }) | Select-Object -First 1
                        & $state.ApplyQuota $quotaResult
                    } catch {
                        & $state.ApplyQuota $null
                    } finally {
                        $state.QuotaWorker.Dispose()
                        $state.QuotaRunspace.Dispose()
                        $state.QuotaWorker = $null
                        $state.QuotaRunspace = $null
                        $state.QuotaAsync = $null
                    }
                } elseif ($state.Phase -eq 'Waiting') {
                    $remaining = ($state.Target - (Get-Date)).TotalSeconds
                    if ($remaining -gt 0) {
                        $wholeSeconds = [int][math]::Ceiling($remaining)
                        $ui.Countdown.Text = '{0:00}:{1:00}:{2:00}' -f [math]::Floor($wholeSeconds / 3600), [math]::Floor(($wholeSeconds % 3600) / 60), ($wholeSeconds % 60)
                        $ui.Progress.Value = [math]::Min(100, [math]::Max(0, 100 * (1 - $remaining / $state.Total)))
                    } else {
                        if ((-$remaining) -gt 60) {
                            & $state.Finish 2 '已错过目标时间超过 60 秒，取消本次发送；请重新设置。'
                            return
                        }
                        $state.Phase = 'Running'
                        $ui.CancelButton.IsEnabled = $false
                        $ui.StartButton.IsEnabled = $false
                        $ui.StartButton.Content = '正在确认…'
                        $ui.StatusTitle.Text = '时间到 · 正在检查并发送'
                        $ui.Countdown.Text = ''
                        $ui.Progress.IsIndeterminate = $true
                        $ui.StatusDetail.Text = '正在检查 Codex 前台与目标草稿，请稍候。'
                        & $state.BeginWorker
                    }
                } elseif ($state.Phase -in 'Binding', 'Running') {
                    $information = $state.Worker.Streams.Information
                    while ($state.InformationCount -lt $information.Count) {
                        $data = $information[$state.InformationCount].MessageData
                        $state.InformationCount++
                        $message = if ($data.PSObject.Properties['Message']) { [string]$data.Message } else { [string]$data }
                        if (-not [string]::IsNullOrWhiteSpace($message)) { $ui.StatusDetail.Text = $message.Trim() }
                    }
                    if ($state.Async.IsCompleted) {
                        try {
                            $result = @($state.Worker.EndInvoke($state.Async))
                            $last = @($result | Where-Object { $_.PSObject.Properties['Code'] -and $_.PSObject.Properties['Message'] })
                            if ($last.Count -eq 0) { throw '没有取得本次结果，请检查目标聊天和日志。' }
                            if ($state.Phase -eq 'Binding') {
                                if ($last[-1].Binding.Hash) {
                                    $state.Binding = $last[-1].Binding
                                    $ui.Progress.IsIndeterminate = $false
                                    $state.Total = [math]::Max(1, ($state.Target - (Get-Date)).TotalSeconds)
                                    $state.Phase = 'Waiting'
                                    $ui.StartButton.IsEnabled = $true
                                    $ui.StartButton.Content = '重新填写'
                                    $ui.StatusTitle.Text = '计划已就绪 · 等待触发'
                                    $ui.TargetText.Text = '目标  ' + $state.Target.ToString('yyyy-MM-dd  HH:mm:ss')
                                    $ui.StatusDetail.Text = if ($state.Binding.Thread) { '已定位唯一草稿。到点会切回原聊天，核对一致后发送。' } elseif ($state.Binding.RowKey) { '已绑定原聊天和草稿。请保持 Codex 打开、屏幕解锁。' } else { '已绑定当前输入框。请停留在原聊天，保持屏幕解锁。' }
                                    & $state.WriteLog ('计划开始：目标=' + $state.Target.ToString('yyyy-MM-dd HH:mm:ss'))
                                    & $state.WriteLog ('草稿已绑定；可定位原聊天=' + [bool]($state.Binding.RowKey -or $state.Binding.Thread))
                                } else {
                                    $state.Phase = 'Idle'
                                    $state.Target = $null
                                    $ui.Progress.IsIndeterminate = $false
                                    $ui.DayBox.IsEnabled = $true
                                    $ui.TimeBox.IsEnabled = $true
                                    $ui.StartButton.Content = '开始倒计时'
                                    $ui.StartButton.IsEnabled = $true
                                    $ui.StatusTitle.Text = '尚未开始倒计时'
                                    $ui.StatusDetail.Text = '确认目标聊天的草稿后，再点击开始。'
                                    $ui.ErrorText.Text = $last[-1].Message
                                }
                            } else {
                                & $state.Finish ([int]$last[-1].Code) ([string]$last[-1].Message) ([bool]$last[-1].Invoked)
                            }
                        } finally {
                            $state.Worker.Dispose()
                            $state.Runspace.Dispose()
                            $state.Worker = $null
                            $state.Runspace = $null
                            $state.Async = $null
                        }
                    }
                }
            } catch {
                if ($null -ne $state.Worker) { $state.Worker.Dispose(); $state.Worker = $null }
                if ($null -ne $state.Runspace) { $state.Runspace.Dispose(); $state.Runspace = $null }
                & $state.Finish 1 ('任务已停止，请检查目标聊天和日志。' + $_.Exception.Message)
            }
        }.GetNewClosure())
        if (-not $state.QuotaAsync) { & $state.ApplyQuota $null }
        $timer.Start()
        [void]$window.ShowDialog()
        return [int]$state.ExitCode
    } finally {
        if ($timer) { $timer.Stop() }
        if ($state.Worker) { $state.Worker.Dispose() }
        if ($state.Runspace) { $state.Runspace.Dispose() }
        $state.Binding = $null
        if ($state.QuotaWorker) {
            try {
                if ($state.QuotaAsync -and -not $state.QuotaAsync.IsCompleted) { $state.QuotaWorker.Stop() }
            } finally {
                $state.QuotaWorker.Dispose()
                if ($state.QuotaRunspace) { $state.QuotaRunspace.Dispose() }
            }
        } elseif ($state.QuotaRunspace) { $state.QuotaRunspace.Dispose() }
    }
}
