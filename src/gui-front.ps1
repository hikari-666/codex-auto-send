function Show-SenderWindow([string]$PreviewPath = '') {
    $logPath = $log
    $runIdentifier = $runId
    $log = $logPath
    $runId = $runIdentifier
    $state = @{
        Phase = 'Loading'; ExitCode = 0; Target = $null; Total = 1; Defaults = $null; Edited = @{}
        QuotaWorker = $null; QuotaRunspace = $null; QuotaAsync = $null
        CreateDefault = (Get-Item Function:\Get-DefaultSchedule).ScriptBlock
        Worker = $null; Runspace = $null; Async = $null; InformationCount = 0
        Control = [hashtable]::Synchronized(@{ Stop = $false; DraftCount = 0; Excluded = 0 })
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
    <SolidColorBrush x:Key="Secondary" Color="#CDD7F0"/>
    <SolidColorBrush x:Key="Lilac" Color="#DCD4FF"/>
    <SolidColorBrush x:Key="Mint" Color="#9DFFE4"/>
    <LinearGradientBrush x:Key="Rim" StartPoint="0.09,0" EndPoint="0.85,1">
      <GradientStop Offset="0" Color="#D1EBF6FF"/>
      <GradientStop Offset="0.20" Color="#5CBDC9FF"/>
      <GradientStop Offset="0.48" Color="#296F7CBB"/>
      <GradientStop Offset="0.69" Color="#2570D3EF"/>
      <GradientStop Offset="0.92" Color="#819BDEFF"/>
      <GradientStop Offset="1" Color="#B1F5FFFF"/>
    </LinearGradientBrush>
    <LinearGradientBrush x:Key="Specular" StartPoint="0,0" EndPoint="0,1">
      <GradientStop Offset="0" Color="#35FFFFFF"/>
      <GradientStop Offset="0.10" Color="#14FFFFFF"/>
      <GradientStop Offset="0.38" Color="#07FFFFFF"/>
      <GradientStop Offset="0.68" Color="#00FFFFFF"/>
      <GradientStop Offset="0.94" Color="#08B4D4FF"/>
      <GradientStop Offset="1" Color="#21CBEBFF"/>
    </LinearGradientBrush>
    <!-- GlassSurface layers adapted from LiquidGlass.WPF. See src/liquid-glass.cs for the MIT notice. -->
    <Style x:Key="GlassSurface" TargetType="ContentControl">
      <Setter Property="IsHitTestVisible" Value="False"/>
      <Setter Property="IsTabStop" Value="False"/>
      <Setter Property="Focusable" Value="False"/>
      <Setter Property="Tag" Value="22"/>
      <Setter Property="Background" Value="#A410182F"/>
      <Setter Property="BorderBrush" Value="{StaticResource Rim}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ContentControl">
            <Grid SnapsToDevicePixels="False">
              <Border x:Name="PART_Lens" CornerRadius="{Binding Tag, RelativeSource={RelativeSource TemplatedParent}}"/>
              <Border x:Name="PART_Tint" CornerRadius="{Binding CornerRadius, ElementName=PART_Lens}" Background="{TemplateBinding Background}"/>
              <Border x:Name="PART_Spec" CornerRadius="{Binding CornerRadius, ElementName=PART_Lens}" Background="{StaticResource Specular}"/>
              <Border x:Name="PART_Glint" CornerRadius="{Binding CornerRadius, ElementName=PART_Lens}"/>
              <Border x:Name="PART_Dispersion" Margin="1" CornerRadius="{Binding CornerRadius, ElementName=PART_Lens}" BorderThickness="1.2">
                <Border.BorderBrush>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Offset="0" Color="#53CBB0FF"/>
                    <GradientStop Offset="0.35" Color="#0AB1D0FF"/>
                    <GradientStop Offset="0.7" Color="#0FE2EFFF"/>
                    <GradientStop Offset="1" Color="#428AF7F5"/>
                  </LinearGradientBrush>
                </Border.BorderBrush>
              </Border>
              <Border x:Name="PART_Rim" CornerRadius="{Binding CornerRadius, ElementName=PART_Lens}"
                      BorderThickness="{TemplateBinding BorderThickness}" BorderBrush="{TemplateBinding BorderBrush}"/>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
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
      <Setter Property="Height" Value="52"/>
      <Setter Property="Padding" Value="14,0"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Foreground" Value="#F8FAFF"/>
      <Setter Property="Background" Value="#94222C50"/>
      <Setter Property="BorderBrush" Value="{StaticResource Rim}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid x:Name="Press" Background="Transparent" RenderTransformOrigin="0.5,0.5">
              <Grid.RenderTransform><ScaleTransform/></Grid.RenderTransform>
              <ContentControl x:Name="Glass" Style="{StaticResource GlassSurface}" Tag="26" Background="{TemplateBinding Background}"
                              BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}"/>
              <Border CornerRadius="25" Margin="1" IsHitTestVisible="False">
                <Border.Background>
                  <LinearGradientBrush StartPoint="0.5,0" EndPoint="0.5,1">
                    <GradientStop Color="#67FFFFFF" Offset="0"/>
                    <GradientStop Color="#16FFFFFF" Offset="0.25"/>
                    <GradientStop Color="#00FFFFFF" Offset="0.49"/>
                    <GradientStop Color="#180F2A76" Offset="0.86"/>
                    <GradientStop Color="#2AE6FCFF" Offset="1"/>
                  </LinearGradientBrush>
                </Border.Background>
              </Border>
              <Border x:Name="Tint" CornerRadius="26" Margin="1"/>
              <Border x:Name="Shine" Height="1.4" VerticalAlignment="Top" Margin="23,1,23,0">
                <Border.Background>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                    <GradientStop Offset="0" Color="#00FFFFFF"/>
                    <GradientStop Offset="0.22" Color="#D5FFFFFF"/>
                    <GradientStop Offset="0.82" Color="#00FFFFFF"/>
                  </LinearGradientBrush>
                </Border.Background>
              </Border>
              <StackPanel Orientation="Horizontal" HorizontalAlignment="Center" VerticalAlignment="Center" Margin="{TemplateBinding Padding}">
                <Path x:Name="Glyph" Visibility="Collapsed" Margin="0,0,9,0" VerticalAlignment="Center"
                      SnapsToDevicePixels="False" Stroke="{TemplateBinding Foreground}" StrokeThickness="1.7"
                      StrokeStartLineCap="Round" StrokeEndLineCap="Round" StrokeLineJoin="Round"/>
                <ContentPresenter VerticalAlignment="Center"/>
              </StackPanel>
              <Border x:Name="Focus" CornerRadius="29" Margin="-3" BorderThickness="2" Visibility="Hidden" BorderBrush="#F0ECFF"/>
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
              <Trigger Property="Content" Value="关闭窗口">
                <Setter TargetName="Glyph" Property="Visibility" Value="Visible"/>
                <Setter TargetName="Glyph" Property="Data" Value="M 1,8 L 6,13 15,2"/>
              </Trigger>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Tint" Property="Background" Value="#21FFFFFF"/></Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Tint" Property="Background" Value="#270B142F"/>
                <Setter TargetName="Press" Property="RenderTransform">
                  <Setter.Value><ScaleTransform ScaleX="0.982" ScaleY="0.95"/></Setter.Value>
                </Setter>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="Focus" Property="Visibility" Value="Visible"/></Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Glass" Property="Opacity" Value="0.76"/>
                <Setter TargetName="Tint" Property="Background" Value="Transparent"/>
                <Setter Property="Cursor" Value="Arrow"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Height" Value="58"/>
      <Setter Property="Background" Value="#A5091432"/>
      <Setter Property="Foreground" Value="#FAFCFF"/>
      <Setter Property="CaretBrush" Value="{StaticResource Lilac}"/>
      <Setter Property="SelectionBrush" Value="#9884EF"/>
      <Setter Property="BorderBrush" Value="{StaticResource Rim}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="19,0,48,0"/>
      <Setter Property="FontSize" Value="29"/>
      <Setter Property="FontFamily" Value="Segoe UI Semibold, Microsoft YaHei UI"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Grid Background="Transparent">
              <ContentControl x:Name="Glass" Style="{StaticResource GlassSurface}" Tag="18" Background="{TemplateBinding Background}"
                              BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}"/>
              <TextBlock x:Name="Watermark" Text="{TemplateBinding Tag}" Foreground="#B8C5E8" FontSize="23"
                         Margin="{TemplateBinding Padding}" VerticalAlignment="Center" IsHitTestVisible="False" Visibility="Collapsed"/>
              <ScrollViewer x:Name="PART_ContentHost" Focusable="False" Margin="0,0,0,1"
                            HorizontalScrollBarVisibility="Hidden" VerticalScrollBarVisibility="Hidden"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="Text" Value=""><Setter TargetName="Watermark" Property="Visibility" Value="Visible"/></Trigger>
              <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Glass" Property="BorderBrush" Value="#BCF0FAFF"/></Trigger>
              <Trigger Property="IsKeyboardFocusWithin" Value="True">
                <Setter TargetName="Glass" Property="BorderBrush" Value="{StaticResource Lilac}"/>
                <Setter TargetName="Glass" Property="BorderThickness" Value="2"/>
                <Setter TargetName="Glass" Property="Background" Value="#C81C1F47"/>
                <Setter TargetName="Watermark" Property="Visibility" Value="Collapsed"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Glass" Property="Background" Value="#920C1632"/>
                <Setter TargetName="Glass" Property="BorderBrush" Value="#677785AD"/>
                <Setter Property="Foreground" Value="#E1E9FC"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>
  <Grid Background="#0B1126" ClipToBounds="True">
    <!-- Only this decorative layer is sampled by the lenses. -->
    <Grid x:Name="Backdrop" IsHitTestVisible="False" ClipToBounds="True">
      <Grid.Background>
        <LinearGradientBrush StartPoint="0.20,0" EndPoint="0.91,1">
          <GradientStop Color="#101528" Offset="0"/>
          <GradientStop Color="#111D37" Offset="0.46"/>
          <GradientStop Color="#11152F" Offset="0.82"/>
          <GradientStop Color="#0A1830" Offset="1"/>
        </LinearGradientBrush>
      </Grid.Background>
      <Viewbox Stretch="Fill" SnapsToDevicePixels="False" UseLayoutRounding="False">
        <Canvas Width="664" Height="648" ClipToBounds="True">
          <Ellipse Width="630" Height="640" Canvas.Left="288" Canvas.Top="-177">
            <Ellipse.Fill>
              <RadialGradientBrush>
                <GradientStop Color="#6919CFC3" Offset="0"/>
                <GradientStop Color="#502576CD" Offset="0.44"/>
                <GradientStop Color="#001574D1" Offset="1"/>
              </RadialGradientBrush>
            </Ellipse.Fill>
          </Ellipse>
          <Ellipse Width="608" Height="590" Canvas.Left="-327" Canvas.Top="4">
            <Ellipse.Fill>
              <RadialGradientBrush>
                <GradientStop Color="#935B50E3" Offset="0"/>
                <GradientStop Color="#553551BA" Offset="0.61"/>
                <GradientStop Color="#002D3672" Offset="1"/>
              </RadialGradientBrush>
            </Ellipse.Fill>
          </Ellipse>
          <Ellipse Width="586" Height="505" Canvas.Left="285" Canvas.Top="328">
            <Ellipse.Fill>
              <RadialGradientBrush>
                <GradientStop Color="#985A47D5" Offset="0"/>
                <GradientStop Color="#4E3A339E" Offset="0.58"/>
                <GradientStop Color="#00171955" Offset="1"/>
              </RadialGradientBrush>
            </Ellipse.Fill>
          </Ellipse>
          <!-- A folded, translucent ribbon crosses the countdown and curves behind the inputs. -->
          <Path Data="M -44,344 C 105,16 316,431 497,155 C 561,58 595,-14 734,-14 L 725,142 C 562,95 558,306 350,294 C 130,282 82,147 -44,395 Z">
            <Path.Fill>
              <LinearGradientBrush StartPoint="0.07,0.74" EndPoint="0.87,0.2">
                <GradientStop Color="#847D65FE" Offset="0"/>
                <GradientStop Color="#333661D5" Offset="0.23"/>
                <GradientStop Color="#5E3F72DC" Offset="0.64"/>
                <GradientStop Color="#A423BDC2" Offset="0.88"/>
                <GradientStop Color="#164DA6E7" Offset="1"/>
              </LinearGradientBrush>
            </Path.Fill>
          </Path>
          <Path Data="M 258,296 C 516,304 476,61 672,-16 L 726,117 C 580,61 550,211 454,250 C 392,276 319,284 258,296 Z">
            <Path.Fill>
              <LinearGradientBrush StartPoint="0.6,0.34" EndPoint="0.83,0.77">
                <GradientStop Color="#02ACFEFF" Offset="0"/>
                <GradientStop Color="#509DFDFF" Offset="0.24"/>
                <GradientStop Color="#6D4B8BFE" Offset="0.52"/>
                <GradientStop Color="#506350EB" Offset="0.73"/>
                <GradientStop Color="#00421FD0" Offset="1"/>
              </LinearGradientBrush>
            </Path.Fill>
          </Path>
          <Path Data="M 218,313 C 487,295 484,57 687,-26" StrokeThickness="1.1">
            <Path.Stroke>
              <LinearGradientBrush StartPoint="0.3,0.8" EndPoint="0.97,0.05">
                <GradientStop Color="#001989DF" Offset="0"/><GradientStop Color="#A185F5FF" Offset="0.55"/><GradientStop Color="#0082FFFF" Offset="1"/>
              </LinearGradientBrush>
            </Path.Stroke>
          </Path>
          <Path Data="M 708,65 C 494,76 570,458 170,272 C 481,460 518,194 733,224 Z">
            <Path.Fill>
              <LinearGradientBrush StartPoint="0.2,0.8" EndPoint="0.95,0.2">
                <GradientStop Color="#0032398B" Offset="0"/>
                <GradientStop Color="#766254FC" Offset="0.47"/>
                <GradientStop Color="#CE3588FE" Offset="0.78"/>
                <GradientStop Color="#7358FFE6" Offset="1"/>
              </LinearGradientBrush>
            </Path.Fill>
          </Path>
          <Path Data="M 694,73 C 494,76 570,458 170,272" StrokeThickness="2">
            <Path.Stroke>
              <LinearGradientBrush StartPoint="0.15,0.9" EndPoint="0.97,0.15">
                <GradientStop Color="#006B4BEC" Offset="0"/><GradientStop Color="#896C84FE" Offset="0.47"/><GradientStop Color="#DC8FFFF7" Offset="0.94"/>
              </LinearGradientBrush>
            </Path.Stroke>
          </Path>
          <Path Data="M -50,368 C 81,144 164,411 337,381 C 104,416 72,270 -37,478 Z">
            <Path.Fill>
              <LinearGradientBrush StartPoint="0,0.45" EndPoint="0.48,0.1">
                <GradientStop Color="#699681FB" Offset="0"/><GradientStop Color="#91666FFF" Offset="0.44"/><GradientStop Color="#004D4EA9" Offset="1"/>
              </LinearGradientBrush>
            </Path.Fill>
          </Path>
          <Path Data="M -46,666 C 142,391 468,723 710,303 L 695,569 C 417,712 266,388 60,697 Z">
            <Path.Fill>
              <LinearGradientBrush StartPoint="0.09,0.95" EndPoint="0.99,0.35">
                <GradientStop Color="#521782B0" Offset="0"/><GradientStop Color="#8D3461E1" Offset="0.26"/>
                <GradientStop Color="#41564FA2" Offset="0.49"/><GradientStop Color="#B58B51FA" Offset="0.79"/><GradientStop Color="#301C5E9D" Offset="1"/>
              </LinearGradientBrush>
            </Path.Fill>
          </Path>
          <Path Data="M 64,697 C 248,410 480,758 725,340" StrokeThickness="1.5">
            <Path.Stroke>
              <LinearGradientBrush StartPoint="0,0.9" EndPoint="1,0.12">
                <GradientStop Color="#003E7FFF" Offset="0"/><GradientStop Color="#7D6CCAFD" Offset="0.24"/>
                <GradientStop Color="#2C5466BE" Offset="0.5"/><GradientStop Color="#A3DFA4FF" Offset="0.84"/><GradientStop Color="#005850A0" Offset="1"/>
              </LinearGradientBrush>
            </Path.Stroke>
          </Path>
          <Ellipse Width="490" Height="380" Canvas.Left="-155" Canvas.Top="457">
            <Ellipse.Fill>
              <RadialGradientBrush>
                <GradientStop Color="#6414A5CB" Offset="0"/><GradientStop Color="#00177DB5" Offset="1"/>
              </RadialGradientBrush>
            </Ellipse.Fill>
          </Ellipse>
          <Rectangle Width="664" Height="648">
            <Rectangle.Fill>
              <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                <GradientStop Offset="0" Color="#56081229"/>
                <GradientStop Offset="0.20" Color="#00101936"/>
                <GradientStop Offset="0.42" Color="#26101C37"/>
                <GradientStop Offset="0.48" Color="#59141A37"/>
                <GradientStop Offset="0.57" Color="#23141A37"/>
                <GradientStop Offset="0.85" Color="#08141A37"/>
                <GradientStop Offset="1" Color="#CB09132F"/>
              </LinearGradientBrush>
            </Rectangle.Fill>
          </Rectangle>
        </Canvas>
      </Viewbox>
    </Grid>
    <ScrollViewer x:Name="Viewport" Background="Transparent" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
    <Grid x:Name="Canvas" Margin="26,8,26,6" MaxWidth="760" VerticalAlignment="Center">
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
          <TextBlock Text="到点依次发送各聊天的最新草稿。" FontSize="12" Foreground="{StaticResource Secondary}" Margin="0,4,0,0"/>
        </StackPanel>
        <Grid Grid.Column="2" VerticalAlignment="Center" HorizontalAlignment="Right" Margin="9,0,0,0">
          <ContentControl x:Name="Clock" Style="{StaticResource GlassSurface}" Tag="18" BorderBrush="#67B1D9FF" Background="#92122443"/>
          <StackPanel Orientation="Horizontal" Margin="14,8">
            <Path Style="{StaticResource LineIcon}" Stroke="#BFE3FF" StrokeThickness="1.25" VerticalAlignment="Center" Margin="0,0,8,0"
                  Data="M 8,1 A 7,7 0 1 1 7.99,1 M 8,4 L 8,8 11,10"/>
            <TextBlock x:Name="NowText" VerticalAlignment="Center" FontSize="12" Foreground="#F0F5FF"/>
          </StackPanel>
        </Grid>
      </Grid>

      <!-- A single status surface anchors the countdown, target and progress. -->
      <Grid Grid.Row="1">
        <ContentControl x:Name="Hero" Tag="28" Style="{StaticResource GlassSurface}" BorderThickness="1.2">
          <ContentControl.Background>
            <LinearGradientBrush StartPoint="0.02,0.5" EndPoint="1,0.4">
              <GradientStop Color="#AB161B43" Offset="0"/>
              <GradientStop Color="#98122143" Offset="0.44"/>
              <GradientStop Color="#50233967" Offset="0.72"/>
              <GradientStop Color="#401A3855" Offset="1"/>
            </LinearGradientBrush>
          </ContentControl.Background>
        </ContentControl>
        <Grid>
          <!-- Folded paper plane; purely decorative, never intercepts controls. -->
          <Canvas Width="225" Height="114" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,6,14,0"
                  IsHitTestVisible="False" ClipToBounds="True" SnapsToDevicePixels="False">
            <Canvas.RenderTransform><ScaleTransform ScaleX="1.12" ScaleY="1.12" CenterX="174" CenterY="30"/></Canvas.RenderTransform>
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
            <Path Stroke="#DDEAFF" StrokeThickness="1.2" StrokeLineJoin="Round" Data="M 104,48 L 192,17 142,92 136,70 113,79 120,61 Z">
              <Path.Fill>
                <LinearGradientBrush StartPoint="0.16,0.82" EndPoint="0.77,0">
                  <GradientStop Color="#8668FB" Offset="0"/><GradientStop Color="#BE86C6FF" Offset="0.46"/><GradientStop Color="#F4FFFFFF" Offset="1"/>
                </LinearGradientBrush>
              </Path.Fill>
            </Path>
            <Path Fill="#464397" Data="M 113,79 L 137,70 192,17 Z"/>
            <Path Fill="#AAA7FE" Data="M 113,79 L 120,61 192,17 130,66 Z"/>
            <Path Stroke="#EDFAFF" StrokeThickness="1" StrokeLineJoin="Round" Data="M 99,48 L 192,17 120,61 Z">
              <Path.Fill>
                <LinearGradientBrush StartPoint="0.15,0.2" EndPoint="0.65,0.75">
                  <GradientStop Color="#FFFFFF" Offset="0"/><GradientStop Color="#EEE4FDFF" Offset="0.42"/>
                  <GradientStop Color="#AD89BCFF" Offset="0.96"/><GradientStop Color="#BEDEF3FF" Offset="1"/>
                </LinearGradientBrush>
              </Path.Fill>
            </Path>
            <Path Data="M 130,66 L 192,17 142,93 Z" Stroke="#B4F8FF" StrokeThickness="1.1" StrokeLineJoin="Round">
              <Path.Fill>
                <LinearGradientBrush StartPoint="0.27,0.12" EndPoint="0.69,0.88">
                  <GradientStop Color="#F1F7FFFF" Offset="0"/><GradientStop Color="#E8AFFFF6" Offset="0.42"/>
                  <GradientStop Color="#CE62DFDF" Offset="0.77"/><GradientStop Color="#C197AAFF" Offset="1"/>
                </LinearGradientBrush>
              </Path.Fill>
            </Path>
            <Path Fill="#65FFFFFF" Data="M 130,66 L 192,17 151,61 136,78 Z"/>
            <Path Stroke="#FAFFFFFF" StrokeThickness="1.25" Data="M 100,48 L 192,17 130,66"/>
            <Path Fill="#EFEDFF" Data="M 80,22 Q 81,29 87,29 Q 81,30 80,36 Q 79,30 73,29 Q 79,28 80,22 Z M 191,46 Q 192,51 197,52 Q 192,53 191,58 Q 190,53 185,52 Q 190,51 191,46 Z"/>
            <Ellipse Canvas.Left="54" Canvas.Top="20" Width="3" Height="3" Fill="#B6ABF4"/>
            <Ellipse Canvas.Left="207" Canvas.Top="32" Width="3" Height="3" Fill="#AEDCF4"/>
            <Ellipse Canvas.Left="169" Canvas.Top="91" Width="4" Height="4" Fill="#A0EBE0"/>
          </Canvas>
          <StackPanel Margin="23,16,23,16">
            <Grid MinHeight="99" Margin="0,0,195,0">
              <StackPanel VerticalAlignment="Center">
                <DockPanel>
                  <Ellipse Width="8" Height="8" Fill="{Binding Foreground, ElementName=StatusTitle}" Margin="0,1,8,0" Visibility="{Binding Visibility, ElementName=Countdown}"/>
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
                <TextBlock x:Name="Countdown" Text="00:00:00" FontSize="46" FontFamily="Segoe UI Semibold, Microsoft YaHei UI"
                           Typography.NumeralAlignment="Tabular" Margin="-2,-4,0,0"
                           TextOptions.TextFormattingMode="Ideal" AutomationProperties.Name="倒计时">
                  <TextBlock.Style>
                    <Style TargetType="TextBlock">
                      <Setter Property="Foreground" Value="#F6FFFD"/>
                      <Style.Triggers>
                        <Trigger Property="Text" Value="00:00:00"><Setter Property="Foreground" Value="#EAF1FF"/></Trigger>
                        <Trigger Property="Text" Value=""><Setter Property="Visibility" Value="Collapsed"/></Trigger>
                      </Style.Triggers>
                    </Style>
                  </TextBlock.Style>
                </TextBlock>
                <TextBlock x:Name="TargetText" Text="目标时间将在开始后显示" FontSize="13" Foreground="#EBEFFF" Margin="0,2,0,0"/>
              </StackPanel>
            </Grid>
            <ProgressBar x:Name="Progress" Height="5" Minimum="0" Maximum="100" Value="0" BorderThickness="0" Margin="0,11,0,10"
                         Background="#750D1837" Foreground="{Binding ElementName=StatusTitle, Path=Foreground}">
              <ProgressBar.Template>
                <ControlTemplate TargetType="ProgressBar">
                  <Grid>
                    <Border x:Name="PART_Track" Background="{TemplateBinding Background}" CornerRadius="3" BorderBrush="#33CDE5FF" BorderThickness="0,0,0,1"/>
                    <Border x:Name="PART_Indicator" HorizontalAlignment="Left" CornerRadius="3" Background="{TemplateBinding Foreground}">
                      <Border.OpacityMask>
                        <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                          <GradientStop Offset="0" Color="#C0FFFFFF"/><GradientStop Offset="1" Color="White"/>
                        </LinearGradientBrush>
                      </Border.OpacityMask>
                    </Border>
                  </Grid>
                  <ControlTemplate.Triggers>
                    <Trigger Property="IsIndeterminate" Value="True">
                      <Setter TargetName="PART_Indicator" Property="Opacity" Value="0.45"/>
                    </Trigger>
                  </ControlTemplate.Triggers>
                </ControlTemplate>
              </ProgressBar.Template>
            </ProgressBar>
            <TextBlock x:Name="StatusDetail" Text="倒计时期间，可以随时取消或关闭窗口。" Foreground="#DFEBFF" FontSize="12"/>
          </StackPanel>
        </Grid>
      </Grid>

      <Grid Grid.Row="2" Margin="0,17,0,15">
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="0.82*"/><ColumnDefinition Width="16"/><ColumnDefinition Width="1.18*"/>
        </Grid.ColumnDefinitions>
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <TextBlock Text="发送日期" FontWeight="SemiBold" VerticalAlignment="Center" Margin="1,0,0,8"/>
        <TextBlock x:Name="MonthText" Foreground="{StaticResource Lilac}" FontSize="12" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="76,0,0,8"/>
        <TextBlock Text="发送时间 · 时:分" Grid.Column="2" FontWeight="SemiBold" Margin="1,0,0,8"/>
        <TextBox Grid.Row="1" x:Name="DayBox" Tag="DD" MaxLength="2" AutomationProperties.Name="日"/>
        <Path Grid.Row="1" Style="{StaticResource LineIcon}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,17,0"
              Data="M 4,4 L 18,4 Q 20,4 20,6 L 20,18 Q 20,20 18,20 L 4,20 Q 2,20 2,18 L 2,6 Q 2,4 4,4 Z M 6,1 L 6,6 M 16,1 L 16,6 M 2,9 L 20,9 M 7,14 L 9,14 M 13,14 L 15,14"/>
        <TextBox Grid.Row="1" Grid.Column="2" x:Name="TimeBox" Tag="HH:mm" MaxLength="5" AutomationProperties.Name="时:分"/>
        <Path Grid.Row="1" Grid.Column="2" Style="{StaticResource LineIcon}" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,17,0"
              Data="M 11,2 A 9,9 0 1 1 10.99,2 M 11,6 L 11,11 15,13"/>
        <TextBlock Grid.Row="2" Style="{StaticResource Hint}" Text="年月自动填写，只需输入几号"/>
        <TextBlock Grid.Row="2" Grid.Column="2" x:Name="TimeHint" Style="{StaticResource Hint}" Text="读取额度刷新时间后加 1 分钟"/>
      </Grid>

      <Grid Grid.Row="3">
        <ContentControl x:Name="Policy" Style="{StaticResource GlassSurface}" Background="#98151B39"/>
        <Grid Margin="18,14">
          <Grid.ColumnDefinitions><ColumnDefinition Width="28"/><ColumnDefinition/></Grid.ColumnDefinitions>
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
          <Path Style="{StaticResource LineIcon}" HorizontalAlignment="Left" VerticalAlignment="Center"
                Data="M 1,6 L 10,1 19,6 10,11 Z M 1,10 L 10,15 19,10 M 1,14 L 10,19 19,14"/>
          <TextBlock Grid.Column="1" Text="全部草稿  ·  发送间隔 3～5 秒" FontWeight="SemiBold" VerticalAlignment="Center"/>
          <TextBlock Grid.Row="1" Grid.Column="1" Text="倒计时期间可以新增、修改或清空草稿，无需重新开始。"
                     Foreground="{StaticResource Secondary}" FontSize="12" Margin="0,5,0,0"/>
          <Path Grid.Row="2" Style="{StaticResource LineIcon}" Stroke="#EABF80" VerticalAlignment="Top" HorizontalAlignment="Left" Margin="1,9,0,0"
                Data="M 9,1 A 8,8 0 1 1 8.99,1 M 9,5 L 9,10 M 9,13 L 9,13.15"/>
          <TextBlock Grid.Row="2" Grid.Column="1" Foreground="#FFE0A9" FontSize="12" Margin="0,9,0,0"
                     Text="请保持 Codex 打开、电脑唤醒、屏幕解锁。不想发送的草稿请提前清空。"/>
        </Grid>
      </Grid>
      <TextBlock Grid.Row="4" x:Name="ErrorText" Text=" " MinHeight="17" Margin="2,5,0,5"
                 VerticalAlignment="Center" Foreground="#FFADA9" FontSize="13"/>
      <Grid Grid.Row="5">
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="12"/><ColumnDefinition Width="134"/></Grid.ColumnDefinitions>
        <Button x:Name="StartButton" Content="开始倒计时" Foreground="#101934" BorderThickness="1.2" BorderBrush="#D7EDFDFF" IsDefault="True">
          <Button.Background>
            <LinearGradientBrush StartPoint="0.04,0" EndPoint="0.97,1">
              <GradientStop Color="#F2E8DCFF" Offset="0"/><GradientStop Color="#E6B0AAFF" Offset="0.32"/>
              <GradientStop Color="#E897CCFF" Offset="0.74"/><GradientStop Color="#E59CF6EB" Offset="1"/>
            </LinearGradientBrush>
          </Button.Background>
        </Button>
        <Button x:Name="CancelButton" Grid.Column="2" Content="取消"/>
        <TextBlock Grid.Row="1" Grid.ColumnSpan="3" Text="每份草稿只调用一次，不重复补发。状态日志：%TEMP%\codex-send.log"
                   Foreground="#BCCAE8" FontSize="11" Margin="0,10,0,0" HorizontalAlignment="Center"/>
      </Grid>
    </Grid>
    </ScrollViewer>
  </Grid>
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
        $glass = $null
        if (-not [System.Windows.SystemParameters]::HighContrast) {
            try {
                if (-not ('CodexAutoSend.LiquidGlass' -as [type])) {
                    $references = @('System.dll', 'System.Core.dll', 'System.Xaml.dll',
                        [System.Windows.Window].Assembly.Location, [System.Windows.Media.Visual].Assembly.Location,
                        [System.Windows.DependencyObject].Assembly.Location)
                    Add-Type -ReferencedAssemblies $references -TypeDefinition @'
/* LIQUID_GLASS_SOURCE */
'@ -ErrorAction Stop
                }
                $glass = [CodexAutoSend.LiquidGlass]::new($window, $window.FindName('Backdrop'),
                    [System.Windows.Controls.Control[]]@($window.FindName('Clock'), $window.FindName('Hero'), $ui.DayBox, $ui.TimeBox,
                        $window.FindName('Policy'), $ui.StartButton, $ui.CancelButton))
            } catch {
                Log ('玻璃效果不可用，已使用静态界面。类型=' + $_.Exception.GetType().Name)
            }
        }
        if (-not $glass) { $window.FindName('Backdrop').Opacity = 0.35 }
        $today = Get-Date
        $defaults = Get-DefaultSchedule $today
        $state.Defaults = $defaults
        $state.ShowDate = {
            param([datetime]$Date, [datetime]$Now)
            $when = switch (($Date.Date - $Now.Date).Days) {
                0 { '今天' }
                1 { '明天' }
                2 { '后天' }
                default { $Date.ToString('dddd', [cultureinfo]'zh-CN') }
            }
            $state.DisplayedDate = $Date.Date
            $ui.MonthText.Text = $Date.ToString('yyyy-MM') + ' · ' + $when
        }.GetNewClosure()
        & $state.ShowDate $defaults.Date $today
        $ui.NowText.Text = $today.ToString('yyyy-MM-dd  dddd     HH:mm')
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
            if ($glass) { $glass.Refresh() }
            $bitmap = [System.Windows.Media.Imaging.RenderTargetBitmap]::new(680, 650, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
            $bitmap.Render($surface)
            $encoder = [System.Windows.Media.Imaging.PngBitmapEncoder]::new()
            $encoder.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bitmap))
            $stream = [System.IO.File]::Create($PreviewPath)
            try { $encoder.Save($stream) } finally { $stream.Dispose() }
            return 0
        }

        $window.Tag = $state
        $definitions = foreach ($name in @('Log', 'Get-SendState', 'Initialize-Automation', 'Get-CodexWindow', 'Focus-Codex', 'Read-ComposerText', 'Read-Chat', 'Get-DraftHash', 'Resolve-CodexHome', 'Get-DraftLines', 'ConvertFrom-DraftMap', 'Get-LocalDraft', 'Open-BoundThread', 'New-DraftBinding', 'Get-BoundDraft', 'Test-DraftBinding', 'Read-UI', 'Invoke-Send', 'Invoke-DraftBatch', 'Invoke-ScheduledDrafts')) {
            'function ' + $name + ' {' + [Environment]::NewLine + (Get-Item -LiteralPath ('Function:\' + $name)).Definition + [Environment]::NewLine + '}'
        }
        $workerScript = @'
param([string]$LogPath, [string]$RunIdentifier, [datetime]$Target, $Control)
$ErrorActionPreference = 'Stop'
$MAX_ATTEMPTS = 2
$RETRY_SECONDS = 6
$log = $LogPath
$runId = $RunIdentifier
'@ + [Environment]::NewLine + ($definitions -join [Environment]::NewLine) + [Environment]::NewLine + @'
try {
    Initialize-Automation
    Invoke-ScheduledDrafts $Target $Control
} catch {
    Log ('执行异常，类型=' + $_.Exception.GetType().Name)
    [pscustomobject]@{ Code = 1; Message = '执行遇到问题，已停止。' }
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
            [void]$state.Worker.AddScript($workerScript).AddArgument($logPath).AddArgument($runIdentifier).AddArgument($state.Target).AddArgument($state.Control)
            $state.Async = $state.Worker.BeginInvoke()
        }.GetNewClosure()
        $timer = [System.Windows.Threading.DispatcherTimer]::new()
        $timer.Interval = [timespan]::FromMilliseconds(50)
        $state.PreviewTime = {
            param([datetime]$Now)
            try {
                $plan = & $state.ResolveTarget $ui.DayBox.Text $ui.TimeBox.Text $Now $state.Defaults $state.DisplayedDate
                if ($plan.NeedsTomorrow) {
                    & $state.ShowDate $Now $Now
                    $ui.TargetText.Text = '今天该时刻已过，开始时可改为明天。'
                } else {
                    & $state.ShowDate $plan.Target $Now
                    $label = if ($plan.Target -eq $state.Defaults.Target) { '默认目标  ' } else { '计划目标  ' }
                    $ui.TargetText.Text = $label + $plan.Target.ToString('yyyy-MM-dd  HH:mm:ss')
                }
            } catch {
                $ui.MonthText.Text = $state.DisplayedDate.ToString('yyyy-MM')
                $ui.TargetText.Text = '请填写有效的日期和时间'
            }
        }.GetNewClosure()
        $state.ApplyQuota = {
            param($Quota)
            $readAt = Get-Date
            $state.Defaults = & $state.CreateDefault $readAt $Quota
            $ui.NowText.Text = $readAt.ToString('yyyy-MM-dd  dddd     HH:mm')
            $ui.TimeHint.Text = $state.Defaults.Message
            $state.Phase = 'Filling'
            if (-not $state.Edited.DayBox) { $ui.DayBox.Text = $state.Defaults.DayText }
            if (-not $state.Edited.TimeBox) { $ui.TimeBox.Text = $state.Defaults.TimeText }
            $state.Phase = 'Idle'
            if ($state.Edited.Count -or $state.Defaults.Target) { & $state.PreviewTime $readAt }
            else {
                & $state.ShowDate $readAt $readAt
                $ui.TargetText.Text = '请填写计划发送时间'
            }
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
                param($sender, $eventArgs)
                if ($state.Phase -in 'Loading', 'Idle') { $state.Edited[$sender.Name] = $true }
                if ($state.Phase -eq 'Idle') {
                    $ui.ErrorText.Text = ' '
                    & $state.PreviewTime (Get-Date)
                }
            }.GetNewClosure())
        }
        $state.Finish = {
            param([int]$Code, [string]$Message, [bool]$Invoked = $false)
            $count = $state.Control.DraftCount
            $state.ExitCode = $Code
            $state.Phase = 'Done'
            if ($state.Control.IndexUnavailable) {
                $ui.ErrorText.Text = '后台草稿暂时不可读，本次仅处理可见输入框。'
            } elseif ($state.Control.Excluded) {
                $ui.ErrorText.Text = '另有 {0} 份无法定位到聊天，已跳过。' -f $state.Control.Excluded
            }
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
                # Keep the accepted date, including an explicit move to tomorrow, on re-entry.
                $state.Defaults.Date = $state.Target.Date
                $state.Defaults.DayText = $ui.DayBox.Text
                $state.Defaults.TimeText = $ui.TimeBox.Text
                $state.Defaults.Target = $state.Target
                $state.Phase = 'Idle'
                $state.Target = $null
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
                $schedule = & $state.ResolveTarget $ui.DayBox.Text $ui.TimeBox.Text (Get-Date) $state.Defaults $state.DisplayedDate
                if ($schedule.NeedsTomorrow) {
                    $answer = [System.Windows.MessageBox]::Show($window,
                        ('今天该时刻已过。改为明天 {0:yyyy-MM-dd HH:mm}？' -f $schedule.Target),
                        '确认日期', [System.Windows.MessageBoxButton]::YesNo,
                        [System.Windows.MessageBoxImage]::Question, [System.Windows.MessageBoxResult]::Yes)
                    if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
                }
                $state.Target = $schedule.Target
                $now = Get-Date
                $state.Total = [math]::Max(1, ($state.Target - $now).TotalSeconds)
                $state.Phase = 'Waiting'
                & $state.ShowDate $state.Target $now
                $ui.DayBox.Text = [string]$state.Target.Day
                $ui.TimeBox.Text = $state.Target.ToString('HH:mm')
                $ui.DayBox.IsEnabled = $false
                $ui.TimeBox.IsEnabled = $false
                $ui.StartButton.Content = '重新填写'
                $ui.StatusTitle.Text = '倒计时中'
                $ui.TargetText.Text = '目标  ' + $state.Target.ToString('yyyy-MM-dd  HH:mm:ss')
                $ui.StatusDetail.Text = '到点依次发送各聊天的最新草稿，空草稿自动跳过。'
                & $state.WriteLog ('计划开始：目标=' + $state.Target.ToString('yyyy-MM-dd HH:mm:ss'))
            } catch {
                $ui.ErrorText.Text = $_.Exception.Message
            }
        }.GetNewClosure())
        $ui.CancelButton.Add_Click({
            if ($state.Phase -ne 'Running') { $window.Close(); return }
            $state.Control.Stop = $true
            $ui.CancelButton.IsEnabled = $false
            $ui.CancelButton.Content = '正在停止'
            $ui.StatusDetail.Text = '已请求停止，已执行的发送无法撤回。'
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
                $now = Get-Date
                $clock = $now.ToString('yyyy-MM-dd  dddd     HH:mm')
                if ($ui.NowText.Text -ne $clock) {
                    $ui.NowText.Text = $clock
                    if ($state.Phase -eq 'Waiting') { & $state.ShowDate $state.Target $now }
                    elseif ($state.Phase -eq 'Idle') {
                        if ($ui.TimeBox.Text) { & $state.PreviewTime $now }
                        elseif (-not $state.Edited.Count -and $state.Defaults.Date -ne $now.Date) { & $state.ApplyQuota $null }
                    }
                }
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
                    $remaining = ($state.Target - $now).TotalSeconds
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
                        $ui.CancelButton.Content = '停止后续'
                        $ui.StartButton.IsEnabled = $false
                        $ui.StartButton.Content = '正在处理…'
                        $ui.StatusTitle.Text = '时间到 · 正在读取草稿'
                        $ui.Countdown.Text = ''
                        $ui.Progress.IsIndeterminate = $true
                        $ui.StatusDetail.Text = '正在查找各聊天里的非空草稿。'
                        & $state.BeginWorker
                    }
                } elseif ($state.Phase -eq 'Running') {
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
                            & $state.Finish ([int]$last[-1].Code) ([string]$last[-1].Message) ([bool]$last[-1].Invoked)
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
