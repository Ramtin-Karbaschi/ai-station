using System;
using System.ComponentModel;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace AIStation.Visual
{
    public static class StationPalette
    {
        public static readonly Color Background = ColorTranslator.FromHtml("#101218");
        public static readonly Color Sidebar = ColorTranslator.FromHtml("#151821");
        public static readonly Color Surface = ColorTranslator.FromHtml("#1B1F2A");
        public static readonly Color Selected = ColorTranslator.FromHtml("#322B50");
        public static readonly Color Border = ColorTranslator.FromHtml("#626D84");
        public static readonly Color PanelBorder = ColorTranslator.FromHtml("#343D50");
        public static readonly Color InputBorder = ColorTranslator.FromHtml("#8190AA");
        public static readonly Color Ink = ColorTranslator.FromHtml("#F4F6FC");
        public static readonly Color Secondary = ColorTranslator.FromHtml("#C3CCDE");
        public static readonly Color Muted = ColorTranslator.FromHtml("#ADB8CE");
        public static readonly Color Accent = ColorTranslator.FromHtml("#C2B1FF");
        public static readonly Color AccentInk = ColorTranslator.FromHtml("#231842");
        public static readonly Color AccentText = ColorTranslator.FromHtml("#D1C5FF");
        public static readonly Color Focus = ColorTranslator.FromHtml("#E0D6FF");
        public static readonly Color Online = ColorTranslator.FromHtml("#80E3B9");
        public static readonly Color Alert = ColorTranslator.FromHtml("#FFCF87");
        public static readonly Color Danger = ColorTranslator.FromHtml("#FFA8B7");
        public static readonly Color ErrorSurface = ColorTranslator.FromHtml("#432936");
        public static readonly Color Hover = ColorTranslator.FromHtml("#262944");
        public static readonly Color DisabledFill = ColorTranslator.FromHtml("#222632");
        public static readonly Color DisabledText = ColorTranslator.FromHtml("#AAB4C8");
        public static readonly Color ScrollTrack = ColorTranslator.FromHtml("#2B3242");
        public static readonly Color ScrollThumb = ColorTranslator.FromHtml("#8390AC");
    }

    internal static class Surface
    {
        public static GraphicsPath Rounded(Rectangle bounds, int radius)
        {
            var path = new GraphicsPath();
            if (bounds.Width < 2 * radius || bounds.Height < 2 * radius)
            {
                path.AddRectangle(bounds);
                return path;
            }
            int d = radius * 2;
            path.AddArc(bounds.X, bounds.Y, d, d, 180, 90);
            path.AddArc(bounds.Right - d, bounds.Y, d, d, 270, 90);
            path.AddArc(bounds.Right - d, bounds.Bottom - d, d, d, 0, 90);
            path.AddArc(bounds.X, bounds.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }
    }

    public sealed class StationMenuColors : ProfessionalColorTable
    {
        private static readonly Color Panel = StationPalette.Surface;
        private static readonly Color Selected = StationPalette.Selected;
        private static readonly Color Border = StationPalette.Border;
        public override Color ToolStripDropDownBackground { get { return Panel; } }
        public override Color MenuItemSelected { get { return Selected; } }
        public override Color MenuItemBorder { get { return Border; } }
        public override Color MenuBorder { get { return Border; } }
        public override Color SeparatorDark { get { return Border; } }
        public override Color SeparatorLight { get { return Panel; } }
        public override Color ImageMarginGradientBegin { get { return Panel; } }
        public override Color ImageMarginGradientMiddle { get { return Panel; } }
        public override Color ImageMarginGradientEnd { get { return Panel; } }
        public override Color CheckBackground { get { return Selected; } }
        public override Color CheckSelectedBackground { get { return Selected; } }
        public override Color CheckPressedBackground { get { return Selected; } }
    }

    public sealed class StationMenuRenderer : ToolStripProfessionalRenderer
    {
        public StationMenuRenderer() : base(new StationMenuColors()) { RoundedEdges = false; }

        protected override void OnRenderItemCheck(ToolStripItemImageRenderEventArgs e)
        {
            if (SystemInformation.HighContrast) { base.OnRenderItemCheck(e); return; }
            var area = e.ImageRectangle;
            int x = area.Left + (area.Width - 11) / 2;
            int y = area.Top + (area.Height - 8) / 2;
            using (var pen = new Pen(StationPalette.AccentText, 2f))
                e.Graphics.DrawLines(pen, new[] { new Point(x,y+4), new Point(x+3,y+7), new Point(x+10,y) });
        }
    }

    public sealed class StationPopup : ContextMenuStrip
    {
        private Control anchor;
        private DateTime suppressAnchorClickUntil = DateTime.MinValue;

        public void ToggleFor(Control nextAnchor)
        {
            if (nextAnchor == null || nextAnchor.IsDisposed) return;
            if (Visible && ReferenceEquals(anchor, nextAnchor))
            {
                Close(ToolStripDropDownCloseReason.CloseCalled);
                return;
            }
            if (ReferenceEquals(anchor, nextAnchor) && DateTime.UtcNow < suppressAnchorClickUntil)
            {
                suppressAnchorClickUntil = DateTime.MinValue;
                return;
            }
            anchor = nextAnchor;
            suppressAnchorClickUntil = DateTime.MinValue;
            Show(anchor, new Point(0, anchor.Height));
        }

        protected override void OnClosing(ToolStripDropDownClosingEventArgs e)
        {
            if ((e.CloseReason == ToolStripDropDownCloseReason.AppClicked ||
                 e.CloseReason == ToolStripDropDownCloseReason.AppFocusChange) &&
                anchor != null && !anchor.IsDisposed &&
                anchor.RectangleToScreen(anchor.ClientRectangle).Contains(Control.MousePosition))
            {
                // WinForms dismisses a menu before delivering the anchor's click.
                suppressAnchorClickUntil = DateTime.UtcNow.AddMilliseconds(350);
            }
            base.OnClosing(e);
        }
    }

    public sealed class StationIconButton : Button
    {
        private bool hot;
        private bool pressed;
        public string Glyph { get; set; }
        public Color HoverFill { get; set; }
        public Color DisabledInk { get; set; }

        public StationIconButton()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            FlatStyle = FlatStyle.Flat;
            FlatAppearance.BorderSize = 0;
            Cursor = Cursors.Hand;
            HoverFill = StationPalette.Hover;
            DisabledInk = StationPalette.Muted;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.Clear(Parent != null ? Parent.BackColor : BackColor);
            g.SmoothingMode = SmoothingMode.AntiAlias;
            int diameter = Math.Min(Width, Height) - 6;
            if (diameter < 8) return;
            var disc = new Rectangle((Width - diameter) / 2, (Height - diameter) / 2, diameter, diameter);
            if (Enabled && (hot || pressed))
                using (var hover = new SolidBrush(pressed ? ControlPaint.Dark(HoverFill) : HoverFill))
                    g.FillEllipse(hover, disc);
            var ink = Enabled ? ForeColor : DisabledInk;
            if (Focused && ShowFocusCues)
                using (var outline = new Pen(ink)) g.DrawEllipse(outline, disc);

            var x = Width / 2;
            var y = Height / 2;
            int size = Math.Max(5, diameter / 4);
            using (var fill = new SolidBrush(ink))
            using (var line = new Pen(ink, Math.Max(1.7f, diameter / 15f)) { StartCap = LineCap.Round, EndCap = LineCap.Round })
            {
                switch (Glyph)
                {
                    case "Play":
                        g.FillPolygon(fill, new[] { new Point(x - size + 2, y - size), new Point(x + size, y), new Point(x - size + 2, y + size) });
                        break;
                    case "Stop":
                        using (var rect = Surface.Rounded(new Rectangle(x - size + 1, y - size + 1, size * 2 - 2, size * 2 - 2), 2))
                            g.FillPath(fill, rect);
                        break;
                    case "Restart":
                        const float startAngle = 55f;
                        const float endAngle = 330f;
                        double radians = endAngle * Math.PI / 180.0;
                        float normalX = (float)Math.Cos(radians);
                        float normalY = (float)Math.Sin(radians);
                        float tangentX = -normalY;
                        float tangentY = normalX;
                        var tip = new PointF(x + size * normalX, y + size * normalY);
                        float length = size * 0.62f;
                        float width = size * 0.40f;
                        float baseX = tip.X - length * tangentX;
                        float baseY = tip.Y - length * tangentY;
                        g.DrawArc(line, x - size, y - size, size * 2, size * 2,
                            startAngle, endAngle - startAngle);
                        line.LineJoin = LineJoin.Round;
                        g.DrawLines(line, new[] {
                            new PointF(baseX - width * normalX, baseY - width * normalY),
                            tip,
                            new PointF(baseX + width * normalX, baseY + width * normalY)
                        });
                        break;
                    default:
                        int step = Math.Max(4, size - 2);
                        for (int i = -1; i <= 1; i++) g.FillEllipse(fill, x + i * step - 1, y - 1, 3, 3);
                        break;
                }
            }
        }

        protected override void OnMouseEnter(EventArgs e) { hot = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hot = false; pressed = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseDown(MouseEventArgs e) { pressed = true; Invalidate(); base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e) { pressed = false; Invalidate(); base.OnMouseUp(e); }
        protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
        protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
        protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }
    }

    public sealed class StationListBox : ListBox
    {
        private Point? pointer;
        public Color SelectedFill { get; set; }
        public Color SelectedText { get; set; }
        public Color HoverFill { get; set; }

        [System.Runtime.InteropServices.DllImport("user32.dll")]
        private static extern bool ShowScrollBar(IntPtr window, int bar, bool show);

        public StationListBox()
        {
            DrawMode = DrawMode.OwnerDrawFixed;
            IntegralHeight = false;
            BorderStyle = BorderStyle.None;
            ItemHeight = 29;
            SelectedFill = StationPalette.Selected;
            SelectedText = StationPalette.Focus;
            HoverFill = StationPalette.Hover;
        }

        public void HideNativeScrollBar()
        {
            if (IsHandleCreated) ShowScrollBar(Handle, 1, false);
        }

        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            HideNativeScrollBar();
        }

        protected override void OnDrawItem(DrawItemEventArgs e)
        {
            bool selected = (e.State & DrawItemState.Selected) != 0;
            bool hovered = pointer.HasValue && e.Bounds.Contains(pointer.Value);
            using (var fill = new SolidBrush(selected ? SelectedFill : hovered ? HoverFill : BackColor))
                e.Graphics.FillRectangle(fill, e.Bounds);
            if (e.Index >= 0 && (selected || hovered))
                using (var rail = new SolidBrush(selected ? StationPalette.Accent : StationPalette.ScrollThumb))
                    e.Graphics.FillRectangle(rail, e.Bounds.Left, e.Bounds.Top + 3, selected ? 3 : 2, Math.Max(1, e.Bounds.Height - 6));
            if (e.Index >= 0 && e.Index < Items.Count)
            {
                var item = Items[e.Index];
                var properties = TypeDescriptor.GetProperties(item);
                var bounds = Rectangle.Inflate(e.Bounds, -12, 0);
                var primary = properties.Find("PrimaryText", true);
                var secondary = properties.Find("SecondaryText", true);
                var active = properties.Find("ActiveIndicator", true);
                var flags = TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.SingleLine;
                string caption = primary == null ? GetItemText(item) : Convert.ToString(primary.GetValue(item));
                string detail = secondary == null ? "" : Convert.ToString(secondary.GetValue(item));
                if (active != null && Equals(active.GetValue(item), true))
                {
                    e.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
                    using (var dot = new SolidBrush(StationPalette.Online))
                        e.Graphics.FillEllipse(dot, bounds.Left, bounds.Top + (bounds.Height - 8) / 2, 8, 8);
                    bounds.X += 15;
                    bounds.Width = Math.Max(0, bounds.Width - 15);
                }
                int lineHeight = Font.Height + 1;
                if (!String.IsNullOrEmpty(detail) && bounds.Height >= 2 * lineHeight)
                {
                    int inset = Math.Max(0, (bounds.Height - 2 * lineHeight) / 2);
                    var name = new Rectangle(bounds.X, bounds.Y + inset, bounds.Width, lineHeight);
                    var publisher = new Rectangle(bounds.X, name.Bottom, bounds.Width, lineHeight);
                    TextRenderer.DrawText(e.Graphics, caption, Font, name, selected ? SelectedText : ForeColor, flags);
                    TextRenderer.DrawText(e.Graphics, detail, Font, publisher, StationPalette.Secondary, flags);
                }
                else TextRenderer.DrawText(e.Graphics, String.IsNullOrEmpty(detail) ? caption : GetItemText(item), Font, bounds, selected ? SelectedText : ForeColor, flags);
            }
            if (Focused && (e.State & DrawItemState.Focus) != 0) e.DrawFocusRectangle();
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            int previous = pointer.HasValue ? IndexFromPoint(pointer.Value) : NoMatches;
            pointer = e.Location;
            int current = IndexFromPoint(e.Location);
            if (previous != current)
            {
                if (previous >= 0) Invalidate(GetItemRectangle(previous));
                if (current >= 0) Invalidate(GetItemRectangle(current));
            }
            base.OnMouseMove(e);
        }

        protected override void OnMouseLeave(EventArgs e)
        {
            if (pointer.HasValue)
            {
                int previous = IndexFromPoint(pointer.Value);
                pointer = null;
                if (previous >= 0) Invalidate(GetItemRectangle(previous));
            }
            base.OnMouseLeave(e);
        }
    }

    public sealed class StationGuideText : RichTextBox
    {
        [System.Runtime.InteropServices.DllImport("user32.dll")]
        private static extern IntPtr SendMessage(IntPtr window, int message, IntPtr p1, IntPtr p2);

        public StationGuideText() { ScrollBars = RichTextBoxScrollBars.None; }

        public int VisibleLine { get { return IsHandleCreated ? SendMessage(Handle, 0xCE, IntPtr.Zero, IntPtr.Zero).ToInt32() : 0; } }
        public int DisplayLineCount { get { return IsHandleCreated ? SendMessage(Handle, 0xBA, IntPtr.Zero, IntPtr.Zero).ToInt32() : 1; } }
        public void ShowLine(int line)
        {
            if (IsHandleCreated) SendMessage(Handle, 0xB6, IntPtr.Zero, new IntPtr(line - VisibleLine));
        }
    }

    public sealed class StationButton : Button
    {
        private bool hovered;
        private bool pressed;
        public Color DisabledFill { get; set; }
        public Color DisabledText { get; set; }
        public string NavigationIcon { get; set; }
        public bool CurrentPage { get; set; }

        public StationButton()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            DisabledFill = StationPalette.DisabledFill;
            DisabledText = StationPalette.DisabledText;
            FlatStyle = FlatStyle.Flat;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var graphics = e.Graphics;
            graphics.Clear(Parent != null ? Parent.BackColor : BackColor);
            graphics.SmoothingMode = SmoothingMode.AntiAlias;
            Color fill = Enabled ? (hovered ? FlatAppearance.MouseOverBackColor : BackColor) : DisabledFill;
            if (fill.IsEmpty) fill = BackColor;
            if (Enabled && pressed) fill = ControlPaint.Dark(fill,0.16f);
            var bounds = new Rectangle(0, 0, Width - 1, Height - 1);
            using (var shape = Surface.Rounded(bounds, 6))
            using (var brush = new SolidBrush(fill))
            {
                graphics.FillPath(brush, shape);
                if (Enabled && FlatAppearance.BorderSize != 0)
                    using (var pen = new Pen(FlatAppearance.BorderColor)) graphics.DrawPath(pen, shape);
            }
            if (!String.IsNullOrEmpty(NavigationIcon))
            {
                if (CurrentPage)
                    using (var rail = new SolidBrush(StationPalette.Accent))
                        graphics.FillRectangle(rail, 3, 8, 3, Height - 16);
                DrawNavigationIcon(graphics, 15, (Height - 16) / 2);
            }
            var textBounds = new Rectangle(Padding.Left + 4, Padding.Top,
                Math.Max(1, Width - Padding.Horizontal - 8), Math.Max(1, Height - Padding.Vertical));
            var alignment = TextAlign == ContentAlignment.MiddleLeft
                ? TextFormatFlags.Left : TextFormatFlags.HorizontalCenter;
            TextRenderer.DrawText(graphics, Text, Font, textBounds, Enabled ? ForeColor : DisabledText,
                alignment | TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.SingleLine);
            if (Focused && ShowFocusCues)
            {
                var outline = Rectangle.Inflate(bounds, -3, -3);
                using (var shape = Surface.Rounded(outline, 4))
                using (var pen = new Pen(Enabled ? ForeColor : DisabledText, 2))
                    graphics.DrawPath(pen, shape);
            }
        }

        private void DrawNavigationIcon(Graphics g, int x, int y)
        {
            using (var pen = new Pen(ForeColor, 1.4f))
            {
                switch (NavigationIcon)
                {
                    case "Tools":
                        for (int row = 0; row < 2; row++) for (int col = 0; col < 2; col++)
                            g.DrawRectangle(pen, x + col * 8, y + row * 8, 5, 5);
                        break;
                    case "Models":
                        g.DrawPolygon(pen, new[] { new Point(x+7,y), new Point(x+14,y+4), new Point(x+14,y+12), new Point(x+7,y+16), new Point(x,y+12), new Point(x,y+4) });
                        g.DrawLines(pen,new[] { new Point(x,y+4), new Point(x+7,y+8), new Point(x+14,y+4) });
                        g.DrawLine(pen,x+7,y+8,x+7,y+16);
                        break;
                    case "Ports":
                        for (int i=0; i<3; i++)
                        {
                            int row = y + 3 + i * 5;
                            g.DrawLine(pen,x,row,x+14,row);
                            g.DrawLine(pen,x+(i%2==0?5:10),row-2,x+(i%2==0?5:10),row+2);
                        }
                        break;
                    default:
                        g.DrawRectangle(pen,x+1,y+1,13,14);
                        g.DrawLine(pen,x+4,y+5,x+11,y+5);
                        g.DrawLine(pen,x+4,y+9,x+11,y+9);
                        break;
                }
            }
        }

        protected override void OnMouseDown(MouseEventArgs e) { pressed = true; Invalidate(); base.OnMouseDown(e); }
        protected override void OnMouseUp(MouseEventArgs e) { pressed = false; Invalidate(); base.OnMouseUp(e); }
        protected override void OnMouseCaptureChanged(EventArgs e) { pressed = false; Invalidate(); base.OnMouseCaptureChanged(e); }
        protected override void OnMouseEnter(EventArgs e) { hovered = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hovered = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
        protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }
        protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
    }

    public sealed class StationScrollBar : Control
    {
        private int value;
        private int maximum;
        private int largeChange = 1;
        private bool dragging;
        private int dragOffset;
        private bool hovered;

        public event EventHandler ValueChanged;
        public int SmallChange { get; set; }
        public int Maximum { get { return maximum; } set { maximum = Math.Max(0, value); Invalidate(); } }
        public int LargeChange { get { return largeChange; } set { largeChange = Math.Max(1, value); Invalidate(); } }
        public int Limit { get { return Math.Max(0, Maximum - LargeChange + 1); } }
        public int Value
        {
            get { return value; }
            set
            {
                int next = Math.Max(0, Math.Min(Limit, value));
                if (this.value == next) return;
                this.value = next;
                Invalidate();
                var handler = ValueChanged;
                if (handler != null) handler(this, EventArgs.Empty);
            }
        }

        public StationScrollBar()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.Selectable, true);
            AccessibleRole = AccessibleRole.ScrollBar;
            TabStop = true;
            SmallChange = 40;
        }

        private int ThumbLength
        {
            get
            {
                int track = Math.Max(1, Height - 6);
                return Math.Min(track, Math.Max(30, (int)Math.Round(track * (LargeChange / (double)(Maximum + 1)))));
            }
        }

        private Rectangle Thumb
        {
            get
            {
                int travel = Math.Max(0, Height - 6 - ThumbLength);
                int y = Limit > 0 ? 3 + (int)Math.Round(travel * Value / (double)Limit) : 3;
                int width = hovered || dragging || Focused ? 9 : 7;
                return new Rectangle((Width - width) / 2, y, width, ThumbLength);
            }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.Clear(BackColor);
            if (!Enabled || Limit == 0) return;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            Color track = SystemInformation.HighContrast ? SystemColors.Control : StationPalette.ScrollTrack;
            Color thumb = SystemInformation.HighContrast ? SystemColors.ControlText :
                (hovered || dragging || Focused ? StationPalette.Accent : StationPalette.ScrollThumb);
            using (var path = Surface.Rounded(new Rectangle((Width - 10) / 2, 1, 10, Height - 2), 5))
            using (var brush = new SolidBrush(track)) g.FillPath(brush, path);
            using (var path = Surface.Rounded(Thumb, 4))
            using (var brush = new SolidBrush(thumb)) g.FillPath(brush, path);
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);
            if (e.Button != MouseButtons.Left || Limit == 0) return;
            Focus();
            var rectangle = Thumb;
            if (e.Y >= rectangle.Top && e.Y < rectangle.Bottom)
            {
                dragging = true;
                dragOffset = e.Y - rectangle.Y;
                Capture = true;
                Invalidate();
            }
            else Value += e.Y < rectangle.Top ? -LargeChange : LargeChange;
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            if (!dragging) return;
            int travel = Math.Max(1, Height - 6 - ThumbLength);
            Value = (int)Math.Round((e.Y - dragOffset - 3) * (double)Limit / travel);
        }

        protected override void OnMouseUp(MouseEventArgs e) { Capture = false; base.OnMouseUp(e); }
        protected override void OnMouseCaptureChanged(EventArgs e) { dragging = false; Invalidate(); base.OnMouseCaptureChanged(e); }
        protected override void OnMouseEnter(EventArgs e) { hovered = true; Invalidate(); base.OnMouseEnter(e); }
        protected override void OnMouseLeave(EventArgs e) { hovered = false; Invalidate(); base.OnMouseLeave(e); }
        protected override void OnMouseWheel(MouseEventArgs e)
        {
            Value -= (int)Math.Round(e.Delta / 120.0 * SmallChange);
            if (e is HandledMouseEventArgs) ((HandledMouseEventArgs)e).Handled = true;
            base.OnMouseWheel(e);
        }

        protected override AccessibleObject CreateAccessibilityInstance()
        {
            return new ScrollAccessibleObject(this);
        }

        private sealed class ScrollAccessibleObject : ControlAccessibleObject
        {
            private readonly StationScrollBar scroll;
            public ScrollAccessibleObject(StationScrollBar owner) : base(owner) { scroll = owner; }
            public override string Value
            {
                get { return scroll.Value.ToString(System.Globalization.CultureInfo.InvariantCulture); }
                set { int next; if (int.TryParse(value, out next)) scroll.Value = next; }
            }
        }

        protected override bool IsInputKey(Keys key)
        {
            switch (key & Keys.KeyCode)
            {
                case Keys.Up: case Keys.Down: case Keys.PageUp: case Keys.PageDown:
                case Keys.Home: case Keys.End: return true;
                default: return base.IsInputKey(key);
            }
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            switch (e.KeyCode)
            {
                case Keys.Up: Value -= SmallChange; break;
                case Keys.Down: Value += SmallChange; break;
                case Keys.PageUp: Value -= LargeChange; break;
                case Keys.PageDown: Value += LargeChange; break;
                case Keys.Home: Value = 0; break;
                case Keys.End: Value = Limit; break;
                default: base.OnKeyDown(e); return;
            }
            e.Handled = true;
        }

        protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
        protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }
        protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }
    }
}
