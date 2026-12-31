using System.ComponentModel;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Microsoft.Win32;
using RelayBoxWin.Core;
using Forms = System.Windows.Forms;

namespace RelayBoxWin;

public partial class MainWindow : Window
{
    private readonly RelayBoxClient _client = new();
    private Forms.NotifyIcon? _trayIcon;
    private GlobalHotKey? _hotKey;
    private bool _reallyExiting;
    private bool _suppressSelector;
    private CancellationTokenSource? _toastCts;
    private readonly HashSet<long> _expandedTextIds = [];

    public MainWindow()
    {
        InitializeComponent();
        SetupTrayIcon();

        _client.StateChanged += () => Dispatcher.Invoke(RenderState);
        _client.Downloads.Changed += () => Dispatcher.Invoke(RenderState);
        _client.StatusChanged += msg => Dispatcher.Invoke(() => StatusText.Text = msg);

        Loaded += async (_, _) =>
        {
            var hwnd = new WindowInteropHelper(this).Handle;
            _hotKey = new GlobalHotKey(hwnd, ToggleVisibility);
            RefreshServerSelector();
            await _client.AutoConnectAsync();
            if (_client.Store.Profiles.Count == 0)
            {
                OpenServerManager();
            }
        };
    }

    private void SetupTrayIcon()
    {
        System.Drawing.Icon trayIcon = System.Drawing.SystemIcons.Application;
        try
        {
            var res = System.Windows.Application.GetResourceStream(new Uri("pack://application:,,,/Assets/relaybox.ico"));
            if (res != null)
            {
                trayIcon = new System.Drawing.Icon(res.Stream);
            }
        }
        catch { }

        _trayIcon = new Forms.NotifyIcon
        {
            Icon = trayIcon,
            Text = "RelayBox (Alt+Shift+Space)",
            Visible = true
        };
        _trayIcon.Click += (_, e) =>
        {
            if (e is Forms.MouseEventArgs me && me.Button == Forms.MouseButtons.Left)
            {
                Dispatcher.Invoke(ToggleVisibility);
            }
        };

        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("打开 / 隐藏 (Alt+Shift+Space)", null, (_, _) => Dispatcher.Invoke(ToggleVisibility));
        menu.Items.Add("重新检测局域网", null, (_, _) => Dispatcher.Invoke(async () => await _client.AutoConnectAsync()));
        menu.Items.Add("服务端管理...", null, (_, _) => Dispatcher.Invoke(OpenServerManager));
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add("退出 RelayBox", null, (_, _) => Dispatcher.Invoke(ExitApp));
        _trayIcon.ContextMenuStrip = menu;
    }

    private void ToggleVisibility()
    {
        if (IsVisible && WindowState != WindowState.Minimized)
        {
            Hide();
        }
        else
        {
            Show();
            WindowState = WindowState.Normal;
            Activate();
            Focus();
            _ = _client.AutoConnectAsync();
        }
    }

    private void ExitApp()
    {
        _reallyExiting = true;
        _hotKey?.Dispose();
        if (_trayIcon != null)
        {
            _trayIcon.Visible = false;
            _trayIcon.Dispose();
        }
        _client.Dispose();
        System.Windows.Application.Current.Shutdown();
    }

    protected override void OnClosing(CancelEventArgs e)
    {
        if (!_reallyExiting)
        {
            e.Cancel = true;
            Hide();
            return;
        }
        base.OnClosing(e);
    }

    private void RefreshServerSelector()
    {
        _suppressSelector = true;
        var profiles = _client.Store.Profiles;
        ServerSelector.ItemsSource = profiles;
        ServerSelector.DisplayMemberPath = "Name";
        ServerSelector.SelectedItem = profiles.FirstOrDefault(p => p.Id == _client.ActiveServer?.Id);
        _suppressSelector = false;
    }

    private async void ServerSelector_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressSelector) return;
        if (ServerSelector.SelectedItem is ServerProfile p)
        {
            await _client.SelectServerAsync(p);
        }
    }

    private void RenderState()
    {
        StatusDot.Fill = _client.IsConnected
            ? new SolidColorBrush(System.Windows.Media.Color.FromRgb(34, 197, 94))
            : new SolidColorBrush(System.Windows.Media.Color.FromRgb(245, 158, 11));
        var activeDl = _client.Downloads.ActiveCount;
        DownloadsBtn.Content = activeDl > 0 ? $"下载({activeDl})" : "下载";
        RefreshServerSelector();

        FeedPanel.Children.Clear();
        if (_client.HasMore)
        {
            var moreBtn = new System.Windows.Controls.Button
            {
                Content = "加载更早消息",
                HorizontalAlignment = System.Windows.HorizontalAlignment.Center,
                Margin = new Thickness(0, 0, 0, 10),
                Padding = new Thickness(12, 4, 12, 4)
            };
            moreBtn.Click += async (_, _) => await _client.LoadOlderMessagesAsync();
            FeedPanel.Children.Add(moreBtn);
        }

        if (_client.Messages.Count == 0)
        {
            FeedPanel.Children.Add(new TextBlock
            {
                Text = _client.ActiveServer == null
                    ? "请先点右上角「设置」添加公司或家里的 RelayBox 服务端。"
                    : "还没有内容。直接 Ctrl+V 粘贴截图、拖入文件，或在下方发文字。",
                Foreground = (System.Windows.Media.Brush)FindResource("MutedBrush"),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(16, 40, 16, 0),
                TextAlignment = TextAlignment.Center
            });
            return;
        }

        foreach (var msg in _client.Messages)
        {
            FeedPanel.Children.Add(BuildMessageCard(msg));
        }
        FeedScroller.ScrollToEnd();
    }

    private UIElement BuildMessageCard(RelayMessage msg)
    {
        var border = new Border
        {
            Background = (System.Windows.Media.Brush)FindResource("CardBrush"),
            BorderBrush = msg.Pinned
                ? new SolidColorBrush(System.Windows.Media.Color.FromRgb(245, 158, 11))
                : (System.Windows.Media.Brush)FindResource("BorderBrushDark"),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(10),
            Margin = new Thickness(0, 0, 0, 10)
        };

        var stack = new StackPanel();

        // Meta row
        var meta = new DockPanel { Margin = new Thickness(0, 0, 0, 6) };
        var badge = new Border
        {
            Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(40, 59, 130, 246)),
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(7, 2, 7, 2),
            Child = new TextBlock
            {
                Text = msg.DeviceName,
                FontSize = 11,
                Foreground = new SolidColorBrush(System.Windows.Media.Color.FromRgb(147, 197, 253))
            }
        };
        DockPanel.SetDock(badge, Dock.Left);
        meta.Children.Add(badge);

        var timeBlock = new TextBlock
        {
            Text = msg.FormattedTime,
            FontSize = 11,
            Foreground = (System.Windows.Media.Brush)FindResource("MutedBrush"),
            HorizontalAlignment = System.Windows.HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Center
        };
        meta.Children.Add(timeBlock);
        stack.Children.Add(meta);

        // Content
        if (msg.IsImage && _client.ActiveServer != null)
        {
            var url = msg.HasThumb
                ? _client.Api.ThumbUrl(_client.ActiveServer, msg.Id)
                : _client.Api.FileUrl(_client.ActiveServer, msg.Id);
            var img = new System.Windows.Controls.Image
            {
                MaxHeight = 220,
                Stretch = Stretch.Uniform,
                Margin = new Thickness(0, 0, 0, 6),
                HorizontalAlignment = System.Windows.HorizontalAlignment.Left
            };
            try
            {
                var bmp = new BitmapImage();
                bmp.BeginInit();
                bmp.UriSource = new Uri(url);
                bmp.CacheOption = BitmapCacheOption.OnLoad;
                bmp.EndInit();
                img.Source = bmp;
            }
            catch { }
            stack.Children.Add(img);
        }
        else if (msg.IsFile)
        {
            var fileBox = new Border
            {
                Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(20, 255, 255, 255)),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(8),
                Margin = new Thickness(0, 0, 0, 6),
                Child = new StackPanel
                {
                    Children =
                    {
                        new TextBlock
                        {
                            Text = $"{(msg.IsVideo ? "🎬" : "📄")} {msg.FileName ?? "文件"}",
                            FontWeight = FontWeights.Medium,
                            TextWrapping = TextWrapping.Wrap
                        },
                        new TextBlock
                        {
                            Text = msg.FormattedSize,
                            FontSize = 11,
                            Foreground = (System.Windows.Media.Brush)FindResource("MutedBrush")
                        }
                    }
                }
            };
            stack.Children.Add(fileBox);
        }

        if (!string.IsNullOrEmpty(msg.Text))
        {
            var isLong = IsLongText(msg.Text);
            var isExpanded = _expandedTextIds.Contains(msg.Id);
            var shouldCollapse = _client.Store.CollapseLongText && isLong && !isExpanded;
            var displayText = shouldCollapse ? TruncatePreview(msg.Text) : msg.Text;

            stack.Children.Add(new System.Windows.Controls.TextBox
            {
                Text = displayText,
                IsReadOnly = true,
                BorderThickness = new Thickness(0),
                Background = System.Windows.Media.Brushes.Transparent,
                Foreground = (System.Windows.Media.Brush)FindResource("TextBrush"),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, isLong && _client.Store.CollapseLongText ? 2 : 6)
            });

            if (_client.Store.CollapseLongText && isLong)
            {
                var toggleBtn = new System.Windows.Controls.Button
                {
                    Content = isExpanded ? "收起" : "展开全文",
                    HorizontalAlignment = System.Windows.HorizontalAlignment.Left,
                    Background = System.Windows.Media.Brushes.Transparent,
                    Foreground = (System.Windows.Media.Brush)FindResource("AccentBrush"),
                    BorderThickness = new Thickness(0),
                    Padding = new Thickness(0, 2, 6, 4),
                    FontSize = 11,
                    Cursor = System.Windows.Input.Cursors.Hand,
                    Margin = new Thickness(0, 0, 0, 4)
                };
                toggleBtn.Click += (_, _) =>
                {
                    if (_expandedTextIds.Contains(msg.Id)) _expandedTextIds.Remove(msg.Id);
                    else _expandedTextIds.Add(msg.Id);
                    RenderState();
                };
                stack.Children.Add(toggleBtn);
            }
        }

        // Inline download status bar (Telegram-like)
        if (_client.ActiveServer != null)
        {
            var dl = _client.Downloads.Find(_client.ActiveServer.Id, msg.Id);
            if (dl != null)
            {
                var dlBox = new Border
                {
                    Background = new SolidColorBrush(System.Windows.Media.Color.FromArgb(25, 255, 255, 255)),
                    CornerRadius = new CornerRadius(6),
                    Padding = new Thickness(8, 6, 8, 6),
                    Margin = new Thickness(0, 0, 0, 6)
                };
                var dlStack = new StackPanel();
                var row = new DockPanel();
                if (dl.State == DownloadState.Downloading)
                {
                    var pauseBtn = MakeActionBtn("暂停");
                    DockPanel.SetDock(pauseBtn, Dock.Right);
                    pauseBtn.Click += (_, _) => _client.Downloads.Cancel(dl.Id);
                    row.Children.Add(pauseBtn);
                    row.Children.Add(new TextBlock
                    {
                        Text = $"下载中 · {dl.FormattedProgress}",
                        FontSize = 11,
                        Foreground = (System.Windows.Media.Brush)FindResource("MutedBrush"),
                        VerticalAlignment = VerticalAlignment.Center
                    });
                    dlStack.Children.Add(row);
                    dlStack.Children.Add(new System.Windows.Controls.ProgressBar
                    {
                        Height = 4,
                        Minimum = 0,
                        Maximum = 100,
                        Value = dl.Progress * 100,
                        Margin = new Thickness(0, 4, 0, 0)
                    });
                }
                else if (dl.State == DownloadState.Completed)
                {
                    if (!string.IsNullOrEmpty(dl.LocalPath) && File.Exists(dl.LocalPath))
                    {
                        var openBtn = MakeActionBtn("打开目录");
                        DockPanel.SetDock(openBtn, Dock.Right);
                        openBtn.Click += (_, _) => System.Diagnostics.Process.Start("explorer.exe", $"/select,\"{dl.LocalPath}\"");
                        row.Children.Add(openBtn);
                    }
                    row.Children.Add(new TextBlock
                    {
                        Text = $"✓ 已下载 ({DownloadRecord.FormatBytes(Math.Max(dl.TotalBytes, dl.ReceivedBytes))})",
                        FontSize = 11,
                        Foreground = new SolidColorBrush(System.Windows.Media.Color.FromRgb(34, 197, 94)),
                        VerticalAlignment = VerticalAlignment.Center
                    });
                    dlStack.Children.Add(row);
                }
                else
                {
                    var resumeBtn = MakeActionBtn("继续下载");
                    DockPanel.SetDock(resumeBtn, Dock.Right);
                    resumeBtn.Click += (_, _) => _client.Downloads.StartDownload(_client.ActiveServer, msg, dl.LocalPath);
                    row.Children.Add(resumeBtn);
                    row.Children.Add(new TextBlock
                    {
                        Text = $"⚠ {dl.ErrorMessage ?? "下载中断"}",
                        FontSize = 11,
                        Foreground = new SolidColorBrush(System.Windows.Media.Color.FromRgb(245, 158, 11)),
                        VerticalAlignment = VerticalAlignment.Center
                    });
                    dlStack.Children.Add(row);
                }
                dlBox.Child = dlStack;
                stack.Children.Add(dlBox);
            }
        }

        // Actions
        var actions = new WrapPanel { Margin = new Thickness(0, 2, 0, 0) };
        if (!string.IsNullOrEmpty(msg.Text))
        {
            var copyTextBtn = MakeActionBtn("复制文字");
            copyTextBtn.Click += (_, _) =>
            {
                System.Windows.Clipboard.SetText(msg.Text);
                ShowToast("已复制文字");
            };
            actions.Children.Add(copyTextBtn);
        }
        if (msg.IsImage && _client.ActiveServer != null)
        {
            var copyImgBtn = MakeActionBtn("复制原图");
            copyImgBtn.Click += async (_, _) =>
            {
                try
                {
                    var bytes = await _client.Api.DownloadBytesAsync(_client.Api.FileUrl(_client.ActiveServer, msg.Id));
                    using var ms = new MemoryStream(bytes);
                    var bmp = new BitmapImage();
                    bmp.BeginInit();
                    bmp.StreamSource = ms;
                    bmp.CacheOption = BitmapCacheOption.OnLoad;
                    bmp.EndInit();
                    bmp.Freeze();
                    System.Windows.Clipboard.SetImage(bmp);
                    ShowToast("已复制原图到剪贴板");
                }
                catch (Exception ex)
                {
                    ShowToast($"复制失败: {ex.Message}");
                }
            };
            actions.Children.Add(copyImgBtn);
        }
        if ((msg.IsImage || msg.IsFile) && _client.ActiveServer != null)
        {
            var saveBtn = MakeActionBtn("保存");
            saveBtn.Click += (_, _) =>
            {
                if (_client.Store.AskSaveLocation)
                {
                    var dlg = new Microsoft.Win32.SaveFileDialog { FileName = msg.FileName ?? $"file-{msg.Id}" };
                    if (dlg.ShowDialog() == true)
                    {
                        _client.Downloads.StartDownload(_client.ActiveServer, msg, dlg.FileName, path =>
                        {
                            Dispatcher.Invoke(() => ShowToast($"下载完成：{Path.GetFileName(path)}"));
                        });
                    }
                }
                else
                {
                    _client.Downloads.StartDownload(_client.ActiveServer, msg, null, path =>
                    {
                        Dispatcher.Invoke(() => ShowToast($"已保存到 下载\\{Path.GetFileName(path)}"));
                    });
                }
            };
            actions.Children.Add(saveBtn);
        }

        var pinBtn = MakeActionBtn(msg.Pinned ? "★ 已收藏" : "☆ 收藏");
        pinBtn.Click += async (_, _) => await _client.TogglePinAsync(msg);
        actions.Children.Add(pinBtn);

        var delBtn = MakeActionBtn("删除");
        delBtn.Click += async (_, _) => await _client.DeleteMessageAsync(msg);
        actions.Children.Add(delBtn);

        stack.Children.Add(actions);
        border.Child = stack;
        return border;
    }

    private static System.Windows.Controls.Button MakeActionBtn(string text) => new()
    {
        Content = text,
        Padding = new Thickness(8, 2, 8, 2),
        Margin = new Thickness(0, 0, 6, 4),
        FontSize = 11
    };

    private async void SendText_Click(object sender, RoutedEventArgs e) => await SendInputTextAsync();

    private async void InputBox_PreviewKeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        if (e.Key == Key.Enter && (Keyboard.Modifiers & ModifierKeys.Shift) == 0)
        {
            e.Handled = true;
            await SendInputTextAsync();
        }
    }

    private async void Window_PreviewKeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        if (e.Key == Key.V && (Keyboard.Modifiers & ModifierKeys.Control) != 0)
        {
            if (System.Windows.Clipboard.ContainsImage() || System.Windows.Clipboard.ContainsFileDropList())
            {
                e.Handled = true;
                await PasteAndSendClipboardAsync();
            }
        }
    }

    private async Task SendInputTextAsync()
    {
        var text = InputBox.Text.Trim();
        if (string.IsNullOrEmpty(text)) return;
        InputBox.Clear();
        try
        {
            await _client.SendTextAsync(text);
        }
        catch (Exception ex)
        {
            ShowToast($"发送失败: {ex.Message}");
        }
    }

    private async void PasteAndSend_Click(object sender, RoutedEventArgs e) => await PasteAndSendClipboardAsync();

    private async Task PasteAndSendClipboardAsync()
    {
        if (_client.ActiveServer == null)
        {
            ShowToast("请先配置服务端");
            return;
        }
        if (System.Windows.Clipboard.ContainsFileDropList())
        {
            var files = System.Windows.Clipboard.GetFileDropList().Cast<string>().Where(File.Exists).ToArray();
            if (files.Length > 0)
            {
                await UploadLocalFilesAsync(files);
                return;
            }
        }
        if (System.Windows.Clipboard.ContainsImage())
        {
            var img = System.Windows.Clipboard.GetImage();
            if (img != null)
            {
                using var ms = new MemoryStream();
                var encoder = new PngBitmapEncoder();
                encoder.Frames.Add(BitmapFrame.Create(img));
                encoder.Save(ms);
                ms.Position = 0;
                var name = $"screenshot-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}.png";
                await UploadSingleStreamAsync(ms, ms.Length, name, "image/png", 1, 1);
                ShowToast("已发送剪贴板截图");
                return;
            }
        }
        if (System.Windows.Clipboard.ContainsText())
        {
            var text = System.Windows.Clipboard.GetText();
            if (!string.IsNullOrWhiteSpace(text))
            {
                await _client.SendTextAsync(text);
                ShowToast("已发送剪贴板文字");
                return;
            }
        }
        ShowToast("剪贴板为空");
    }

    private async void PickFiles_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new Microsoft.Win32.OpenFileDialog { Multiselect = true };
        if (dlg.ShowDialog() == true && dlg.FileNames.Length > 0)
        {
            await UploadLocalFilesAsync(dlg.FileNames);
        }
    }

    private void Window_DragOver(object sender, System.Windows.DragEventArgs e)
    {
        e.Effects = e.Data.GetDataPresent(System.Windows.DataFormats.FileDrop)
            ? System.Windows.DragDropEffects.Copy
            : System.Windows.DragDropEffects.None;
        e.Handled = true;
    }

    private async void Window_Drop(object sender, System.Windows.DragEventArgs e)
    {
        if (e.Data.GetData(System.Windows.DataFormats.FileDrop) is string[] files && files.Length > 0)
        {
            var valid = files.Where(File.Exists).ToArray();
            if (valid.Length > 0)
            {
                await UploadLocalFilesAsync(valid);
            }
        }
    }

    private async Task UploadLocalFilesAsync(string[] paths)
    {
        if (_client.ActiveServer == null)
        {
            ShowToast("请先配置服务端");
            return;
        }
        for (int i = 0; i < paths.Length; i++)
        {
            var path = paths[i];
            var fi = new FileInfo(path);
            await using var fs = File.OpenRead(path);
            await UploadSingleStreamAsync(fs, fi.Length, fi.Name, GuessMime(fi.Extension), i + 1, paths.Length);
        }
        ShowToast(paths.Length == 1 ? "上传完成" : $"已上传 {paths.Length} 个文件");
    }

    private async Task UploadSingleStreamAsync(Stream stream, long length, string fileName, string mime, int idx, int total)
    {
        UploadBar.Visibility = Visibility.Visible;
        UploadLabel.Text = total > 1 ? $"({idx}/{total}) 正在上传 {fileName}" : $"正在上传 {fileName}";
        UploadProgress.Value = 0;
        UploadPercent.Text = "0%";
        try
        {
            await _client.UploadStreamAsync(stream, length, fileName, mime, ratio =>
            {
                Dispatcher.Invoke(() =>
                {
                    var pct = (int)(ratio * 100);
                    UploadProgress.Value = pct;
                    UploadPercent.Text = $"{pct}%";
                });
            });
        }
        catch (Exception ex)
        {
            ShowToast($"上传失败: {ex.Message}");
        }
        finally
        {
            UploadBar.Visibility = Visibility.Collapsed;
        }
    }

    private void OpenDownloads_Click(object sender, RoutedEventArgs e)
    {
        var dlg = new DownloadsWindow(_client) { Owner = this };
        dlg.ShowDialog();
    }

    private void OpenSettings_Click(object sender, RoutedEventArgs e) => OpenServerManager();

    private void OpenServerManager()
    {
        var dlg = new ServerManagerWindow(_client) { Owner = this };
        dlg.ShowDialog();
        RenderState();
    }

    private static bool IsLongText(string text)
    {
        if (text.Length > 160) return true;
        int lines = 1;
        foreach (var ch in text)
        {
            if (ch == '\n' && ++lines > 4) return true;
        }
        return false;
    }

    private static string TruncatePreview(string text)
    {
        var lines = text.Split('\n');
        var preview = string.Join("\n", lines.Take(4));
        if (preview.Length > 160) preview = preview[..160];
        return preview.TrimEnd() + "…";
    }

    private async void ShowToast(string text)
    {
        _toastCts?.Cancel();
        _toastCts = new CancellationTokenSource();
        var ct = _toastCts.Token;
        ToastText.Text = text;
        ToastBanner.Visibility = Visibility.Visible;
        try
        {
            await Task.Delay(1800, ct);
            ToastBanner.Visibility = Visibility.Collapsed;
        }
        catch { }
    }

    private static string GuessMime(string ext) => ext.ToLowerInvariant() switch
    {
        ".png" => "image/png",
        ".jpg" or ".jpeg" => "image/jpeg",
        ".gif" => "image/gif",
        ".webp" => "image/webp",
        ".mp4" => "video/mp4",
        ".mov" => "video/quicktime",
        ".mkv" => "video/x-matroska",
        ".pdf" => "application/pdf",
        ".zip" => "application/zip",
        ".txt" or ".md" => "text/plain",
        _ => "application/octet-stream"
    };
}
