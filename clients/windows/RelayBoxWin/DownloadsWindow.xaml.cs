using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using RelayBoxWin.Core;

namespace RelayBoxWin;

public partial class DownloadsWindow : Window
{
    private readonly RelayBoxClient _client;

    public DownloadsWindow(RelayBoxClient client)
    {
        InitializeComponent();
        _client = client;
        _client.Downloads.Changed += OnDownloadsChanged;
        Closed += (_, _) => _client.Downloads.Changed -= OnDownloadsChanged;
        Render();
    }

    private void OnDownloadsChanged() => Dispatcher.Invoke(Render);

    private void Render()
    {
        ListPanel.Children.Clear();
        var records = _client.Downloads.Snapshot();
        if (records.Count == 0)
        {
            ListPanel.Children.Add(new TextBlock
            {
                Text = "暂无下载记录。",
                Foreground = (System.Windows.Media.Brush)FindResource("MutedBrush"),
                Margin = new Thickness(0, 32, 0, 0),
                HorizontalAlignment = System.Windows.HorizontalAlignment.Center
            });
            return;
        }

        foreach (var rec in records)
        {
            var card = new Border
            {
                Background = (System.Windows.Media.Brush)FindResource("CardBrush"),
                BorderBrush = (System.Windows.Media.Brush)FindResource("BorderBrushDark"),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(10),
                Margin = new Thickness(0, 0, 0, 8)
            };

            var stack = new StackPanel();
            var top = new DockPanel();
            var actions = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal };
            DockPanel.SetDock(actions, Dock.Right);

            if (rec.State == DownloadState.Downloading)
            {
                var pauseBtn = new System.Windows.Controls.Button { Content = "暂停", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(4, 0, 0, 0), FontSize = 11 };
                pauseBtn.Click += (_, _) => _client.Downloads.Cancel(rec.Id);
                actions.Children.Add(pauseBtn);
            }
            else if (rec.State == DownloadState.Completed && !string.IsNullOrEmpty(rec.LocalPath) && File.Exists(rec.LocalPath))
            {
                var openBtn = new System.Windows.Controls.Button { Content = "打开目录", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(4, 0, 0, 0), FontSize = 11 };
                openBtn.Click += (_, _) => Process.Start("explorer.exe", $"/select,\"{rec.LocalPath}\"");
                actions.Children.Add(openBtn);
            }
            else if (rec.State is DownloadState.Failed or DownloadState.Cancelled)
            {
                var srv = _client.Store.Profiles.FirstOrDefault(p => p.Id == rec.ServerId);
                if (srv != null)
                {
                    var resumeBtn = new System.Windows.Controls.Button { Content = "继续下载", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(4, 0, 0, 0), FontSize = 11 };
                    resumeBtn.Click += (_, _) =>
                    {
                        var stub = new RelayMessage { Id = rec.MessageId, FileName = rec.FileName, FileSize = rec.TotalBytes, MimeType = rec.MimeType, Type = "file" };
                        _client.Downloads.StartDownload(srv, stub, rec.LocalPath);
                    };
                    actions.Children.Add(resumeBtn);
                }
            }

            var rmBtn = new System.Windows.Controls.Button { Content = "删除", Padding = new Thickness(8, 2, 8, 2), Margin = new Thickness(4, 0, 0, 0), FontSize = 11 };
            rmBtn.Click += (_, _) => _client.Downloads.Remove(rec.Id);
            actions.Children.Add(rmBtn);

            top.Children.Add(actions);
            top.Children.Add(new TextBlock
            {
                Text = rec.FileName,
                FontWeight = FontWeights.Medium,
                TextTrimming = TextTrimming.CharacterEllipsis,
                VerticalAlignment = VerticalAlignment.Center
            });
            stack.Children.Add(top);

            if (rec.State == DownloadState.Downloading)
            {
                stack.Children.Add(new System.Windows.Controls.ProgressBar
                {
                    Height = 5,
                    Minimum = 0,
                    Maximum = 100,
                    Value = rec.Progress * 100,
                    Margin = new Thickness(0, 6, 0, 4)
                });
                stack.Children.Add(new TextBlock
                {
                    Text = rec.FormattedProgress,
                    FontSize = 11,
                    Foreground = (System.Windows.Media.Brush)FindResource("MutedBrush")
                });
            }
            else if (rec.State == DownloadState.Completed)
            {
                stack.Children.Add(new TextBlock
                {
                    Text = $"✓ 已完成 · {DownloadRecord.FormatBytes(Math.Max(rec.TotalBytes, rec.ReceivedBytes))}",
                    FontSize = 11,
                    Foreground = new SolidColorBrush(System.Windows.Media.Color.FromRgb(34, 197, 94)),
                    Margin = new Thickness(0, 4, 0, 0)
                });
            }
            else
            {
                stack.Children.Add(new TextBlock
                {
                    Text = $"⚠ {rec.ErrorMessage ?? "已中断"}",
                    FontSize = 11,
                    Foreground = new SolidColorBrush(System.Windows.Media.Color.FromRgb(245, 158, 11)),
                    Margin = new Thickness(0, 4, 0, 0)
                });
            }

            card.Child = stack;
            ListPanel.Children.Add(card);
        }
    }

    private void ClearCompleted_Click(object sender, RoutedEventArgs e) => _client.Downloads.ClearCompleted();
    private void Close_Click(object sender, RoutedEventArgs e) => Close();
}
