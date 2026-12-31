using System.Windows;
using RelayBoxWin.Core;

namespace RelayBoxWin;

public partial class ServerManagerWindow : Window
{
    private readonly RelayBoxClient _client;

    public ServerManagerWindow(RelayBoxClient client)
    {
        InitializeComponent();
        _client = client;
        AskSaveCheckBox.IsChecked = _client.Store.AskSaveLocation;
        CollapseTextCheckBox.IsChecked = _client.Store.CollapseLongText;
        RefreshList();
    }

    private void RefreshList()
    {
        ServerList.ItemsSource = null;
        ServerList.ItemsSource = _client.Store.Profiles;
    }

    private void ShareQR_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is not ServerProfile p) return;
        var qrUrl = $"{p.BaseUrl}/api/pair/qr?token={Uri.EscapeDataString(p.Token)}&host={Uri.EscapeDataString(p.Host)}";
        var uri = p.ToPairingUri();

        var win = new Window
        {
            Title = $"分享配置：{p.Name}",
            Width = 340,
            Height = 420,
            Owner = this,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            ResizeMode = ResizeMode.NoResize,
            Background = (System.Windows.Media.Brush)FindResource("PanelBrush"),
            Foreground = (System.Windows.Media.Brush)FindResource("TextBrush")
        };

        var stack = new System.Windows.Controls.StackPanel
        {
            Margin = new Thickness(20),
            HorizontalAlignment = System.Windows.HorizontalAlignment.Center
        };
        stack.Children.Add(new System.Windows.Controls.TextBlock
        {
            Text = p.Name,
            FontSize = 16,
            FontWeight = FontWeights.SemiBold,
            HorizontalAlignment = System.Windows.HorizontalAlignment.Center
        });
        stack.Children.Add(new System.Windows.Controls.TextBlock
        {
            Text = $"{p.Host}:{p.Port}",
            FontSize = 12,
            Foreground = (System.Windows.Media.Brush)FindResource("MutedBrush"),
            HorizontalAlignment = System.Windows.HorizontalAlignment.Center,
            Margin = new Thickness(0, 2, 0, 12)
        });

        var qrImg = new System.Windows.Controls.Image { Width = 220, Height = 220 };
        try
        {
            var bmp = new System.Windows.Media.Imaging.BitmapImage();
            bmp.BeginInit();
            bmp.UriSource = new Uri(qrUrl);
            bmp.CacheOption = System.Windows.Media.Imaging.BitmapCacheOption.OnLoad;
            bmp.EndInit();
            qrImg.Source = bmp;
        }
        catch { }

        stack.Children.Add(new System.Windows.Controls.Border
        {
            Background = System.Windows.Media.Brushes.White,
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(10),
            HorizontalAlignment = System.Windows.HorizontalAlignment.Center,
            Child = qrImg
        });

        var copyBtn = new System.Windows.Controls.Button
        {
            Content = "复制配对链接 (relaybox://pair?...)",
            Padding = new Thickness(12, 6, 12, 6),
            Margin = new Thickness(0, 14, 0, 0),
            Background = (System.Windows.Media.Brush)FindResource("AccentBrush"),
            Foreground = System.Windows.Media.Brushes.White,
            BorderThickness = new Thickness(0)
        };
        copyBtn.Click += (_, _) =>
        {
            System.Windows.Clipboard.SetText(uri);
            copyBtn.Content = "✓ 已复制到剪贴板";
        };
        stack.Children.Add(copyBtn);

        win.Content = stack;
        win.ShowDialog();
    }

    private async void SwitchServer_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is ServerProfile p)
        {
            await _client.SelectServerAsync(p);
            DialogResult = true;
        }
    }

    private async void DeleteServer_Click(object sender, RoutedEventArgs e)
    {
        if ((sender as FrameworkElement)?.Tag is ServerProfile p)
        {
            _client.Store.Remove(p.Id);
            RefreshList();
            if (_client.ActiveServer?.Id == p.Id)
            {
                await _client.AutoConnectAsync();
            }
        }
    }

    private async void ParsePairUri_Click(object sender, RoutedEventArgs e)
    {
        var parsed = ServerProfile.ParsePairingUri(PairUriBox.Text);
        if (parsed == null)
        {
            ErrorText.Text = "无法解析配对链接，请确认以 relaybox://pair? 开头";
            return;
        }
        _client.Store.Upsert(parsed);
        await _client.SelectServerAsync(parsed);
        PairUriBox.Clear();
        ErrorText.Text = "";
        RefreshList();
    }

    private async void ManualAdd_Click(object sender, RoutedEventArgs e)
    {
        var host = HostBox.Text.Trim();
        var token = TokenBox.Password.Trim();
        if (!int.TryParse(PortBox.Text.Trim(), out var port) || string.IsNullOrEmpty(host) || string.IsNullOrEmpty(token))
        {
            ErrorText.Text = "请填写完整的主机 IP、端口和 Access Token";
            return;
        }
        try
        {
            ErrorText.Text = "正在测试连接...";
            var ping = await _client.Api.PingAsync(host, port);
            var profile = new ServerProfile
            {
                Id = ping.ServerId,
                Name = string.IsNullOrWhiteSpace(NameBox.Text) ? ping.Name : NameBox.Text.Trim(),
                Host = host,
                Port = port,
                Token = token
            };
            _client.Store.Upsert(profile);
            await _client.SelectServerAsync(profile);
            TokenBox.Clear();
            ErrorText.Text = "";
            RefreshList();
        }
        catch (Exception ex)
        {
            ErrorText.Text = $"连接失败：{ex.Message}";
        }
    }

    private void AskSaveCheckBox_Changed(object sender, RoutedEventArgs e)
    {
        if (_client == null) return;
        _client.Store.AskSaveLocation = AskSaveCheckBox.IsChecked == true;
    }

    private void CollapseTextCheckBox_Changed(object sender, RoutedEventArgs e)
    {
        if (_client == null) return;
        _client.Store.CollapseLongText = CollapseTextCheckBox.IsChecked == true;
    }

    private void Close_Click(object sender, RoutedEventArgs e) => Close();
}
