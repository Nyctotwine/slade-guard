using System;
using System.Collections.Generic;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;
using System.Windows.Threading;

namespace Guard
{
    public sealed class TourStep
    {
        public string Title = "";
        public string Body = "";
        public Func<FrameworkElement> Target;
        public Action Prepare;
    }

    /// <summary>
    /// Step-by-step coach marks: dims the window, cuts a hole around the target
    /// control and shows a small card with 上一步 / 下一步.
    /// </summary>
    public sealed class TourOverlay
    {
        private readonly Window _window;
        private readonly Panel _root;
        private readonly List<TourStep> _steps = new List<TourStep>();
        private Canvas _canvas;
        private int _index;
        private bool _active;

        public Action Finished;

        public TourOverlay(Window window, Panel root)
        {
            _window = window;
            _root = root;
            _window.SizeChanged += delegate { if (_active) Render(); };
            _window.PreviewKeyDown += OnKeyDown;
        }

        public bool IsActive { get { return _active; } }

        public void Start(IEnumerable<TourStep> steps)
        {
            _steps.Clear();
            _steps.AddRange(steps);
            if (_steps.Count == 0) return;
            _index = 0;
            _active = true;

            if (_canvas == null)
            {
                _canvas = new Canvas { Background = Brushes.Transparent, IsHitTestVisible = true };
                Grid.SetRowSpan(_canvas, 8);
                _canvas.HorizontalAlignment = HorizontalAlignment.Stretch;
                _canvas.VerticalAlignment = VerticalAlignment.Stretch;
                _root.Children.Add(_canvas);
            }
            _canvas.Visibility = Visibility.Visible;
            ShowStep();
        }

        private void ShowStep()
        {
            var step = _steps[_index];
            if (step.Prepare != null)
            {
                step.Prepare();
                _window.Dispatcher.BeginInvoke(new Action(Render), DispatcherPriority.Loaded);
            }
            Render();
        }

        private void Render()
        {
            if (!_active || _canvas == null) return;
            _canvas.Children.Clear();

            double w = _canvas.ActualWidth > 0 ? _canvas.ActualWidth : _window.ActualWidth;
            double h = _canvas.ActualHeight > 0 ? _canvas.ActualHeight : _window.ActualHeight;
            if (w < 10 || h < 10) { _window.Dispatcher.BeginInvoke(new Action(Render), DispatcherPriority.Loaded); return; }

            var step = _steps[_index];
            var target = step.Target != null ? step.Target() : null;

            double x = Math.Max(16, (w - 340) / 2), y = 80, tw = 0, th = 0;
            if (target != null && target.IsVisible)
            {
                var origin = target.TransformToVisual(_canvas).Transform(new Point(0, 0));
                x = origin.X;
                y = origin.Y;
                tw = target.ActualWidth;
                th = target.ActualHeight;
            }

            var dim = new SolidColorBrush(Color.FromArgb(0xB4, 0x0F, 0x17, 0x2A));
            dim.Freeze();

            if (tw > 0 && th > 0)
            {
                AddRect(0, 0, w, Math.Max(0, y - 6), dim);
                AddRect(0, y + th + 6, w, Math.Max(0, h - (y + th + 6)), dim);
                AddRect(0, Math.Max(0, y - 6), Math.Max(0, x - 6), th + 12, dim);
                AddRect(x + tw + 6, Math.Max(0, y - 6), Math.Max(0, w - (x + tw + 6)), th + 12, dim);

                var ring = new Border
                {
                    Width = tw + 12,
                    Height = th + 12,
                    CornerRadius = new CornerRadius(10),
                    BorderThickness = new Thickness(2),
                    BorderBrush = new SolidColorBrush(Theme.Accent),
                    Background = new SolidColorBrush(Color.FromArgb(0x14, Theme.Accent.R, Theme.Accent.G, Theme.Accent.B)),
                    IsHitTestVisible = false
                };
                Canvas.SetLeft(ring, x - 6);
                Canvas.SetTop(ring, y - 6);
                _canvas.Children.Add(ring);
            }
            else
            {
                AddRect(0, 0, w, h, dim);
            }

            var card = BuildCard();
            card.Measure(new Size(340, double.PositiveInfinity));
            double cardH = card.DesiredSize.Height;
            if (cardH < 10) cardH = 150;

            double cardX = Math.Min(Math.Max(16, x), Math.Max(16, w - 340 - 16));
            double cardY;
            if (tw > 0 && y + th + 14 + cardH < h - 16) cardY = y + th + 14;
            else if (tw > 0 && y - 14 - cardH > 16) cardY = y - 14 - cardH;
            else cardY = Math.Max(16, (h - cardH) / 2);

            Canvas.SetLeft(card, cardX);
            Canvas.SetTop(card, cardY);
            _canvas.Children.Add(card);
        }

        private void AddRect(double x, double y, double w, double h, Brush fill)
        {
            if (w <= 0 || h <= 0) return;
            var r = new Rectangle { Width = w, Height = h, Fill = fill, IsHitTestVisible = false };
            Canvas.SetLeft(r, x);
            Canvas.SetTop(r, y);
            _canvas.Children.Add(r);
        }

        private Border BuildCard()
        {
            var card = new Border
            {
                Width = 340,
                Background = Brushes.White,
                CornerRadius = new CornerRadius(10),
                BorderThickness = new Thickness(1),
                BorderBrush = new SolidColorBrush(Color.FromRgb(0xE4, 0xE6, 0xEA)),
                Padding = new Thickness(16),
                Effect = new System.Windows.Media.Effects.DropShadowEffect
                {
                    BlurRadius = 18,
                    ShadowDepth = 0,
                    Opacity = 0.18
                }
            };

            var stack = new StackPanel();
            stack.Children.Add(new TextBlock
            {
                Text = (_index + 1) + " / " + _steps.Count,
                FontSize = 10.5,
                Foreground = new SolidColorBrush(Color.FromRgb(0x98, 0xA2, 0xB3)),
                Margin = new Thickness(0, 0, 0, 6)
            });
            stack.Children.Add(new TextBlock
            {
                Text = _steps[_index].Title,
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = new SolidColorBrush(Color.FromRgb(0x0F, 0x17, 0x2A)),
                TextWrapping = TextWrapping.Wrap,
                Margin = new Thickness(0, 0, 0, 6)
            });
            stack.Children.Add(new TextBlock
            {
                Text = _steps[_index].Body,
                FontSize = 11.5,
                LineHeight = 18,
                Foreground = new SolidColorBrush(Color.FromRgb(0x66, 0x70, 0x85)),
                TextWrapping = TextWrapping.Wrap
            });

            var buttons = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                HorizontalAlignment = HorizontalAlignment.Right,
                Margin = new Thickness(0, 14, 0, 0)
            };
            buttons.Children.Add(MakeButton("跳过", "Ghost", delegate { Finish(); }));
            var prev = MakeButton("上一步", "Ghost", delegate { if (_index > 0) { _index--; ShowStep(); } });
            prev.IsEnabled = _index > 0;
            prev.Margin = new Thickness(8, 0, 0, 0);
            buttons.Children.Add(prev);
            var next = MakeButton(_index == _steps.Count - 1 ? "完成" : "下一步", "Primary",
                delegate { if (_index == _steps.Count - 1) Finish(); else { _index++; ShowStep(); } });
            next.Margin = new Thickness(8, 0, 0, 0);
            buttons.Children.Add(next);
            stack.Children.Add(buttons);

            card.Child = stack;
            return card;
        }

        private Button MakeButton(string text, string styleKey, RoutedEventHandler onClick)
        {
            var b = new Button
            {
                Content = text,
                Height = 28,
                Padding = new Thickness(12, 0, 12, 0),
                FontSize = 11.5,
                Style = (Style)Application.Current.Resources[styleKey]
            };
            b.Click += onClick;
            return b;
        }

        private void OnKeyDown(object sender, KeyEventArgs e)
        {
            if (!_active) return;
            if (e.Key == Key.Escape) { Finish(); e.Handled = true; }
            else if (e.Key == Key.Right) { if (_index < _steps.Count - 1) { _index++; ShowStep(); } else Finish(); e.Handled = true; }
            else if (e.Key == Key.Left) { if (_index > 0) { _index--; ShowStep(); } e.Handled = true; }
        }

        public void Finish()
        {
            if (!_active) return;
            _active = false;
            if (_canvas != null) _canvas.Visibility = Visibility.Collapsed;
            if (Finished != null) Finished();
        }
    }
}
