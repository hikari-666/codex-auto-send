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
        Control = [hashtable]::Synchronized(@{ Stop = $false })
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
        WindowStartupLocation="CenterScreen" Background="#0E111B" Foreground="#F4F5FC"
        FontFamily="Microsoft YaHei UI, Segoe UI Emoji" FontSize="14"
        UseLayoutRounding="True" SnapsToDevicePixels="True" TextOptions.TextFormattingMode="Display">
  <Window.Resources>
    <!-- SenderIcon resource inserted by build-sender.ps1. -->
    <SolidColorBrush x:Key="Secondary" Color="#AFB9D1"/>
    <SolidColorBrush x:Key="Lilac" Color="#C9BAFF"/>
    <SolidColorBrush x:Key="Mint" Color="#97ECD6"/>
    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="#F4F5FC"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
    <Style x:Key="Hint" TargetType="TextBlock" BasedOn="{StaticResource {x:Type TextBlock}}">
      <Setter Property="Foreground" Value="{StaticResource Secondary}"/>
      <Setter Property="FontSize" Value="12"/>
      <Setter Property="Margin" Value="1,7,0,0"/>
    </Style>
    <Style x:Key="LineIcon" TargetType="Path">
      <Setter Property="Stroke" Value="{StaticResource Lilac}"/>
      <Setter Property="StrokeThickness" Value="1.6"/>
      <Setter Property="StrokeLineJoin" Value="Round"/>
      <Setter Property="StrokeStartLineCap" Value="Round"/>
      <Setter Property="StrokeEndLineCap" Value="Round"/>
      <Setter Property="IsHitTestVisible" Value="False"/>
      <Setter Property="SnapsToDevicePixels" Value="False"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Height" Value="47"/>
      <Setter Property="Padding" Value="14,0"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="#E5E9F6"/>
      <Setter Property="Background" Value="#202639"/>
      <Setter Property="BorderBrush" Value="#39425A"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid>
              <Border x:Name="Surface" Background="{TemplateBinding Background}" CornerRadius="11"
                      BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}"/>
              <Border x:Name="Tint" CornerRadius="11"/>
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}">
                <Path x:Name="Glyph" Visibility="Collapsed" Margin="0,0,9,0" VerticalAlignment="Center"
                      SnapsToDevicePixels="False" Stroke="{TemplateBinding Foreground}" StrokeThickness="1.7"
                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/>
                <ContentPresenter VerticalAlignment="Center"/>
              </StackPanel>
              <Border x:Name="Focus" CornerRadius="13" Margin="-3" BorderThickness="2" Visibility="Hidden" BorderBrush="#F0ECFF"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="Content" Value="开始倒计时">
                <Setter TargetName="Glyph" Property="Visibility" Value="Visible"/>
                <Setter TargetName="Glyph" Property="Fill" Value="#191729"/>
                <Setter TargetName="Glyph" Property="Data" Value="M 1,1 L 11,7 1,13 Z"/>
              </Trigger>
              <Trigger Property="Content" Value="重新填写">
                <Setter TargetName="Glyph" Property="Visibility" Value="Visible"/>
                <Setter TargetName="Glyph" Property="Data" Value="M 1,14 L 2,10 11,1 14,4 5,13 Z M 9,3 L 12,6"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Tint" Property="Background" Value="#23FFFFFF"/></Trigger>
              <Trigger Property="IsPressed" Value="True"><Setter TargetName="Tint" Property="Background" Value="#30000000"/></Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Focus" Property="Visibility" Value="Visible"/></Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Surface" Property="Opacity" Value="0.72"/>
                <Setter TargetName="Tint" Property="Background" Value="Transparent"/>
                <Setter Property="Cursor" Value="Arrow"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Height" Value="56"/>
      <Setter Property="Background" Value="#191F2F"/>
      <Setter Property="Foreground" Value="#F5F6FF"/>
      <Setter Property="CaretBrush" Value="{StaticResource Lilac}"/>
      <Setter Property="SelectionBrush" Value="#9884EF"/>
      <Setter Property="BorderBrush" Value="#414966"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="16,0,48,0"/>
      <Setter Property="FontSize" Value="29"/>
      <Setter Property="FontFamily" Value="Segoe UI Semibold, Microsoft YaHei UI"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Grid>
              <Border x:Name="Field" CornerRadius="10" Background="{TemplateBinding Background}"
                      BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}"/>
              <TextBlock x:Name="Watermark" Text="{TemplateBinding Tag}" Foreground="#8490AE" FontSize="23"
                         Margin="{TemplateBinding Padding}" VerticalAlignment="Center" IsHitTestVisible="False" Visibility="Collapsed"/>
              <ScrollViewer x:Name="PART_ContentHost" Focusable="False" Margin="0,0,0,1"
                            HorizontalScrollBarVisibility="Hidden" VerticalScrollBarVisibility="Hidden"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="Text" Value=""><Setter TargetName="Watermark" Property="Visibility" Value="Visible"/></Trigger>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Field" Property="BorderBrush" Value="#7B81A6"/></Trigger>
              <Trigger Property="IsKeyboardFocusWithin" Value="True">
                <Setter TargetName="Field" Property="BorderBrush" Value="{StaticResource Lilac}"/>
                <Setter TargetName="Field" Property="BorderThickness" Value="2"/>
                <Setter TargetName="Field" Property="Background" Value="#211F34"/>
                <Setter TargetName="Watermark" Property="Visibility" Value="Collapsed"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Field" Property="Background" Value="#141927"/>
                <Setter TargetName="Field" Property="BorderBrush" Value="#2D354B"/>
                <Setter Property="Foreground" Value="#BCC4D8"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <ScrollViewer Background="#0E111B" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
    <Grid x:Name="Canvas" Margin="26,16,26,14" MaxWidth="760" VerticalAlignment="Center">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <Grid Margin="0,0,0,15">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/><ColumnDefinition/>
        </Grid.ColumnDefinitions>
        <Image x:Name="AppIcon" Source="{StaticResource SenderIcon}" Width="46" Height="46" Margin="0,0,12,0"
               RenderOptions.BitmapScalingMode="HighQuality"/>
        <StackPanel Grid.Column="1" VerticalAlignment="Center">
          <TextBlock Text="Codex 定时发送" FontSize="22" FontWeight="SemiBold"/>
          <TextBlock Text="设好一个时间，到点依次发送各个聊天的草稿。" FontSize="12" Foreground="{StaticResource Secondary}" Margin="0,4,0,0"/>
        </StackPanel>
        <TextBlock Grid.Column="2" x:Name="NowText" VerticalAlignment="Center" TextAlignment="Right" FontSize="12"
                   Margin="12,0,0,0" Foreground="{StaticResource Secondary}"/>
      </Grid>

      <!-- A single status surface anchors the countdown, target and progress. -->
      <Border Grid.Row="1" CornerRadius="17" BorderThickness="1" BorderBrush="#414769">
        <Border.Background>
          <LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.1">
            <GradientStop Color="#1B2239" Offset="0"/>
            <GradientStop Color="#242745" Offset="0.64"/>
            <GradientStop Color="#273B53" Offset="1"/>
          </LinearGradientBrush>
        </Border.Background>
        <Grid>
          <!-- Folded paper plane; purely decorative, never intercepts controls. -->
          <Canvas Width="225" Height="114" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,3,10,0"
                  IsHitTestVisible="False" ClipToBounds="True" SnapsToDevicePixels="False">
            <Ellipse Canvas.Left="39" Canvas.Top="0" Width="183" Height="114">
              <Ellipse.Fill>
                <RadialGradientBrush>
                  <GradientStop Color="#4663CFCB" Offset="0"/>
                  <GradientStop Color="#007DADFC" Offset="1"/>
                </RadialGradientBrush>
              </Ellipse.Fill>
            </Ellipse>
            <Path Stroke="#4E9FAFE5" StrokeThickness="1" Data="M 73,99 L 111,87 M 94,102 L 121,93 M 192,75 L 208,70 M 184,83 L 202,77"/>
            <Path Stroke="#B7C3F7" StrokeThickness="1.6" StrokeDashArray="2,3.1" StrokeDashCap="Round"
                  Data="M 6,90 C 37,91 70,53 48,47 C 29,42 31,87 79,80 C 101,77 110,64 122,60"/>
            <Path Fill="#6B8BBC" Data="M 105,50 L 192,17 142,92 136,70 113,79 120,61 Z"/>
            <Path Fill="#59739B" Data="M 113,79 L 137,70 192,17 Z"/>
            <Path Fill="#A4CDFA" Data="M 113,79 L 120,61 192,17 130,66 Z"/>
            <Path Data="M 99,48 L 192,17 120,61 Z">
              <Path.Fill>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,0.5">
                  <GradientStop Color="#FFF8FF" Offset="0"/><GradientStop Color="#B8D5FF" Offset="1"/>
                </LinearGradientBrush>
              </Path.Fill>
            </Path>
            <Path Data="M 130,66 L 192,17 142,93 Z">
              <Path.Fill>
                <LinearGradientBrush StartPoint="0.3,0.2" EndPoint="0.8,0.9">
                  <GradientStop Color="#E0FFF7" Offset="0"/><GradientStop Color="#9AF3DD" Offset="0.48"/><GradientStop Color="#69C6C2" Offset="1"/>
                </LinearGradientBrush>
              </Path.Fill>
            </Path>
            <Path Stroke="#CCFFFFFF" StrokeThickness="1" Data="M 100,48 L 192,17 130,66"/>
            <Path Fill="#EFEDFF" Data="M 80,22 Q 81,29 87,29 Q 81,30 80,36 Q 79,30 73,29 Q 79,28 80,22 Z M 191,46 Q 192,51 197,52 Q 192,53 191,58 Q 190,53 185,52 Q 190,51 191,46 Z"/>
            <Ellipse Canvas.Left="54" Canvas.Top="20" Width="3" Height="3" Fill="#B6ABF4"/>
            <Ellipse Canvas.Left="207" Canvas.Top="32" Width="3" Height="3" Fill="#AEDCF4"/>
            <Ellipse Canvas.Left="169" Canvas.Top="91" Width="4" Height="4" Fill="#A0EBE0"/>
          </Canvas>
          <StackPanel Margin="21,14,21,14">
            <Grid MinHeight="88" Margin="0,0,210,0">
              <StackPanel VerticalAlignment="Center">
                <DockPanel>
                  <Ellipse Width="7" Height="7" Fill="{Binding Foreground, ElementName=StatusTitle}" Margin="0,1,8,0"/>
                  <TextBlock x:Name="StatusTitle" Text="等待设置时间" FontWeight="SemiBold" Foreground="{StaticResource Mint}">
                    <TextBlock.Style>
                      <Style TargetType="TextBlock" BasedOn="{StaticResource {x:Type TextBlock}}">
                        <Style.Triggers>
                          <DataTrigger Binding="{Binding ElementName=Countdown, Path=Text}" Value="">
                            <Setter Property="FontSize" Value="19"/>
                          </DataTrigger>
                        </Style.Triggers>
                      </Style>
                    </TextBlock.Style>
                  </TextBlock>
                </DockPanel>
                <TextBlock x:Name="Countdown" Text="00:00:00" FontSize="38" FontFamily="Segoe UI Semibold, Microsoft YaHei UI"
                           Typography.NumeralAlignment="Tabular" Margin="-2,-1,0,2"
                           TextOptions.TextFormattingMode="Ideal" AutomationProperties.Name="倒计时">
                  <TextBlock.Style>
                    <Style TargetType="TextBlock">
                      <Setter Property="Foreground" Value="#F6FFFD"/>
                      <Style.Triggers>
                        <Trigger Property="Text" Value="00:00:00"><Setter Property="Foreground" Value="#BDCAE6"/></Trigger>
                        <Trigger Property="Text" Value=""><Setter Property="Visibility" Value="Collapsed"/></Trigger>
                      </Style.Triggers>
                    </Style>
                  </TextBlock.Style>
                </TextBlock>
                <TextBlock x:Name="TargetText" Text="目标时间将在开始后显示" FontSize="13" Foreground="#DADFF3" Margin="0,2,0,0"/>
              </StackPanel>
            </Grid>
            <ProgressBar x:Name="Progress" Height="4" Minimum="0" Maximum="100" Value="0" BorderThickness="0" Margin="0,11,0,10"
                         Background="#424D70" Foreground="{Binding ElementName=StatusTitle, Path=Foreground}"/>
            <TextBlock x:Name="StatusDetail" Text="倒计时期间，可以随时取消或关闭窗口。" Foreground="#C0CAE1" FontSize="12"/>
          </StackPanel>
        </Grid>
      </Border>

      <Grid Grid.Row="2" Margin="0,17,0,15">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="0.82*"/><ColumnDefinition Width="16"/><ColumnDefinition Width="1.18*"/>
        </Grid.ColumnDefinitions>
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <TextBlock Text="日期 · 日" FontWeight="SemiBold" VerticalAlignment="Center" Margin="1,0,0,8"/>
        <TextBlock x:Name="MonthText" Foreground="{StaticResource Lilac}" FontSize="12" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="76,0,0,8"/>
        <TextBlock Text="时间 · 时:分" Grid.Column="2" FontWeight="SemiBold" Margin="1,0,0,8"/>
        <TextBox Grid.Row="1" x:Name="DayBox" Tag="DD" MaxLength="2" AutomationProperties.Name="日"/>
        <Path Grid.Row="1" Style="{StaticResource LineIcon}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,17,0"
              Data="M 4,4 L 18,4 Q 20,4 20,6 L 20,18 Q 20,20 18,20 L 4,20 Q 2,20 2,18 L 2,6 Q 2,4 4,4 Z M 6,1 L 6,6 M 16,1 L 16,6 M 2,9 L 20,9 M 7,14 L 9,14 M 13,14 L 15,14"/>
        <TextBox Grid.Row="1" Grid.Column="2" x:Name="TimeBox" Tag="HH:mm" MaxLength="5" AutomationProperties.Name="时:分"/>
        <Path Grid.Row="1" Grid.Column="2" Style="{StaticResource LineIcon}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,17,0"
              Data="M 11,2 A 9,9 0 1 1 10.99,2 M 11,6 L 11,11 15,13"/>
        <TextBlock Grid.Row="2" Style="{StaticResource Hint}" Text="年月自动填写，只需输入几号"/>
        <TextBlock Grid.Row="2" Grid.Column="2" x:Name="TimeHint" Style="{StaticResource Hint}" Text="读取额度刷新时间后加 1 分钟"/>
      </Grid>

      <Border Grid.Row="3" Background="#171D2C" BorderBrush="#2B3349" BorderThickness="1" CornerRadius="13" Padding="16,13">
        <Grid>
          <Grid.ColumnDefinitions><ColumnDefinition Width="28"/><ColumnDefinition/></Grid.ColumnDefinitions>
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <Path Style="{StaticResource LineIcon}" HorizontalAlignment="Left" VerticalAlignment="Center"
                Data="M 1,6 L 10,1 19,6 10,11 Z M 1,10 L 10,15 19,10 M 1,14 L 10,19 19,14"/>
          <TextBlock Grid.Column="1" Text="全部草稿  ·  发送间隔 3～5 秒" FontWeight="SemiBold" VerticalAlignment="Center"/>
          <TextBlock Grid.Row="1" Grid.Column="1" Text="到点逐个切回聊天，核对后发送。每份最多检查 2 轮，轮间等待 6 秒。"
                     Foreground="{StaticResource Secondary}" FontSize="12" Margin="0,5,0,0"/>
          <Path Grid.Row="2" Style="{StaticResource LineIcon}" Stroke="#EABF80" VerticalAlignment="Top" HorizontalAlignment="Left" Margin="1,9,0,0"
                Data="M 9,1 A 8,8 0 1 1 8.99,1 M 9,5 L 9,10 M 9,13 L 9,13.15"/>
          <TextBlock Grid.Row="2" Grid.Column="1" Foreground="#EAC894" FontSize="12" Margin="0,9,0,0"
                     Text="只发送开始时已有的草稿。新增或修改后请重新开始。保持电脑唤醒、屏幕解锁。"/>
        </Grid>
      </Border>
      <TextBlock Grid.Row="4" x:Name="ErrorText" Text=" " MinHeight="17" Margin="2,8,0,8"
                 VerticalAlignment="Center" Foreground="#FFADA9" FontSize="13"/>
      <Grid Grid.Row="5">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="12"/><ColumnDefinition Width="134"/></Grid.ColumnDefinitions>
        <Button x:Name="StartButton" Content="开始倒计时" Foreground="#191729" BorderThickness="0" IsDefault="True">
          <Button.Background>
            <LinearGradientBrush StartPoint="0,0.5" EndPoint="1,0.5">
              <GradientStop Color="#CCB9FF" Offset="0"/><GradientStop Color="#ABB4FF" Offset="1"/>
            </LinearGradientBrush>
          </Button.Background>
        </Button>
        <Button x:Name="CancelButton" Grid.Column="2" Content="取消"/>
        <TextBlock Grid.Row="1" Grid.ColumnSpan="3" Text="每份草稿只调用一次，不重复补发。状态日志：%TEMP%\codex-send.log"
                   Foreground="#96A2BE" FontSize="11" Margin="0,10,0,0" HorizontalAlignment="Center"/>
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
        $definitions = foreach ($name in @('Log', 'Get-SendState', 'Initialize-Automation', 'Get-CodexWindow', 'Focus-Codex', 'Read-ComposerText', 'Read-Chat', 'Get-DraftHash', 'Resolve-CodexHome', 'Get-DraftLines', 'ConvertFrom-DraftMap', 'Get-LocalDraft', 'Open-BoundThread', 'New-DraftBinding', 'Get-BoundDraft', 'Test-DraftBinding', 'Read-UI', 'Invoke-Send', 'Invoke-DraftBatch')) {
            'function ' + $name + ' {' + [Environment]::NewLine + (Get-Item -LiteralPath ('Function:\' + $name)).Definition + [Environment]::NewLine + '}'
        }
        $workerScript = @'
param([string]$LogPath, [string]$RunIdentifier, [string]$Phase, $Binding, [datetime]$Target, $Control)
$ErrorActionPreference = 'Stop'
$MAX_ATTEMPTS = 2
$RETRY_SECONDS = 6
$log = $LogPath
$runId = $RunIdentifier
'@ + [Environment]::NewLine + ($definitions -join [Environment]::NewLine) + [Environment]::NewLine + @'
try {
    Initialize-Automation
    if ($Phase -eq 'Binding') {
        $excluded = 0
        $drafts = @(New-DraftBinding ([ref]$excluded))
        return [pscustomobject]@{ Code = 0; Message = '已绑定草稿'; Binding = $drafts; Excluded = $excluded }
    }
    if ($Phase -ne 'Running') { throw '任务状态无效。' }
    Invoke-DraftBatch $Binding $Target $Control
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
            [void]$state.Worker.AddScript($workerScript).AddArgument($logPath).AddArgument($runIdentifier).AddArgument($state.Phase).AddArgument($state.Binding).AddArgument($state.Target).AddArgument($state.Control)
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
            $count = $state.Binding.Count
            $state.ExitCode = $Code
            $state.Phase = 'Done'
            $state.Binding = $null
            $ui.Progress.IsIndeterminate = $false
            $ui.Progress.Value = 100
            $ui.Countdown.Text = ''
            $complete = ($Code -eq 0 -or $Invoked)
            $ui.StatusTitle.Text = if ($complete) { '✓  本次任务已结束' } else { '本次任务已停止' }
            if ($count -gt 1) {
                $ui.StatusTitle.Text = if ($complete) { '✓  已执行 {0} 份草稿的发送操作' -f $count } else { '本次批量发送已结束' }
            }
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
            if ($state.Phase -ne 'Running') { $window.Close(); return }
            if ($state.Binding.Count -gt 1) {
                $state.Control.Stop = $true
                $ui.CancelButton.IsEnabled = $false
                $ui.CancelButton.Content = '正在停止'
                $ui.StatusDetail.Text = '已请求停止，已执行的发送无法撤回。'
            }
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
                        $ui.CancelButton.IsEnabled = $state.Binding.Count -gt 1
                        if ($ui.CancelButton.IsEnabled) { $ui.CancelButton.Content = '停止后续' }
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
                        if ($message -match '^第 \d+ / \d+ 份草稿$') { $ui.StatusTitle.Text = '正在处理 · ' + $message }
                        elseif (-not $state.Control.Stop -and -not [string]::IsNullOrWhiteSpace($message)) { $ui.StatusDetail.Text = $message.Trim() }
                    }
                    if ($state.Async.IsCompleted) {
                        try {
                            $result = @($state.Worker.EndInvoke($state.Async))
                            $last = @($result | Where-Object { $_.PSObject.Properties['Code'] -and $_.PSObject.Properties['Message'] })
                            if ($last.Count -eq 0) { throw '没有取得本次结果，请检查目标聊天和日志。' }
                            if ($state.Phase -eq 'Binding') {
                                if ($last[-1].Binding.Count -and $last[-1].Binding[0].Hash) {
                                    $state.Binding = $last[-1].Binding
                                    $count = $state.Binding.Count
                                    $ui.Progress.IsIndeterminate = $false
                                    $state.Total = [math]::Max(1, ($state.Target - (Get-Date)).TotalSeconds)
                                    $state.Phase = 'Waiting'
                                    $ui.StartButton.IsEnabled = $true
                                    $ui.StartButton.Content = '重新填写'
                                    $ui.StatusTitle.Text = '计划已就绪 · {0} 份草稿' -f $count
                                    $ui.TargetText.Text = '目标  ' + $state.Target.ToString('yyyy-MM-dd  HH:mm:ss')
                                    $ui.StatusDetail.Text = if ($count -gt 1) { '到点逐份核对，发送间隔 3～5 秒。改动或删除的草稿将跳过。' }
                                        elseif ($state.Binding[0].Pinned) { '已绑定当前输入框。请保留原聊天和分栏。' }
                                        elseif ($state.Binding[0].Thread) { '已安排 1 份草稿。到点会切回原聊天，核对一致后发送。' }
                                        elseif ($state.Binding[0].RowKey) { '已绑定原聊天和草稿。请保持 Codex 打开、屏幕解锁。' }
                                        else { '已绑定当前输入框。请停留在原聊天，保持屏幕解锁。' }
                                    if ($last[-1].Excluded) {
                                        $ui.ErrorText.Text = '另有 {0} 份无法核对聊天或内容，未加入本次计划。' -f $last[-1].Excluded
                                    }
                                    & $state.WriteLog ('计划开始：目标=' + $state.Target.ToString('yyyy-MM-dd HH:mm:ss'))
                                    & $state.WriteLog ('已安排份数=' + $count + '；无法核对份数=' + $last[-1].Excluded)
                                } else {
                                    $state.Phase = 'Idle'
                                    $state.Target = $null
                                    $ui.Progress.IsIndeterminate = $false
                                    $ui.DayBox.IsEnabled = $true
                                    $ui.TimeBox.IsEnabled = $true
                                    $ui.StartButton.Content = '开始倒计时'
                                    $ui.StartButton.IsEnabled = $true
                                    $ui.StatusTitle.Text = '尚未开始倒计时'
                                    $ui.StatusDetail.Text = '写好草稿后，再点击开始。'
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
