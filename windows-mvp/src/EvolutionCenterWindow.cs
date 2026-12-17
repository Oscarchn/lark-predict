using System;
using System.Collections.Generic;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;

namespace LarkPredictWin
{
    /// <summary>
    /// Washi Bauhaus (和纸墨迹) Strategy Self-Evolution Center:
    /// - Signature 4-column hairline KPI strip with WEIGHT GAUGE capsule progress bars.
    /// - Editorial print-framed pending proposal approval card + Bauhaus keyword pills for active policy.
    /// - Warm Washi (#F6F4EE) canvas, zero neon glare, crisp monochrome hierarchy.
    /// </summary>
    public sealed class EvolutionCenterWindow : Window
    {
        private readonly Func<AppConfig> _getConfig;
        private readonly Func<StrategyPolicy> _getPolicy;
        private readonly Func<TelemetrySummary> _getSummary;
        private readonly Func<List<EvolutionRunRecord>> _getRuns;
        private readonly Func<bool> _isRunningDiagnosis;
        private readonly Func<string> _getLastError;
        private readonly Action _onTriggerDiagnosis;
        private readonly Action<EvolutionRunRecord> _onApproveProposal;
        private readonly Action<EvolutionRunRecord> _onRejectProposal;
        private readonly Action _onRollbackPolicy;
        private readonly Action _onOpenSettings;
        private readonly Action _onClearTelemetry;

        private readonly StackPanel _contentRoot;
        private readonly TextBlock _headerMicro;
        private readonly TextBlock _headerSubtitle;
        private readonly Button _runBtn;
        private readonly Button _rollbackBtn;

        public EvolutionCenterWindow(
            Func<AppConfig> getConfig,
            Func<StrategyPolicy> getPolicy,
            Func<TelemetrySummary> getSummary,
            Func<List<EvolutionRunRecord>> getRuns,
            Func<bool> isRunningDiagnosis,
            Func<string> getLastError,
            Action onTriggerDiagnosis,
            Action<EvolutionRunRecord> onApproveProposal,
            Action<EvolutionRunRecord> onRejectProposal,
            Action onRollbackPolicy,
            Action onOpenSettings,
            Action onClearTelemetry)
        {
            _getConfig = getConfig;
            _getPolicy = getPolicy;
            _getSummary = getSummary;
            _getRuns = getRuns;
            _isRunningDiagnosis = isRunningDiagnosis;
            _getLastError = getLastError;
            _onTriggerDiagnosis = onTriggerDiagnosis;
            _onApproveProposal = onApproveProposal;
            _onRejectProposal = onRejectProposal;
            _onRollbackPolicy = onRollbackPolicy;
            _onOpenSettings = onOpenSettings;
            _onClearTelemetry = onClearTelemetry;

            Title = "LarkPredict · 策略自进化中心";
            Width = 700;
            Height = 730;
            MinWidth = 620;
            MinHeight = 560;
            WindowStartupLocation = WindowStartupLocation.CenterScreen;
            Background = WashiTheme.SurfaceWashi;
            Foreground = WashiTheme.InkPrimary;
            FontFamily = WashiTheme.BodyFont;
            SnapsToDevicePixels = true;
            UseLayoutRounding = true;
            var winIcon = AppIconHelper.LoadWpfWindowIcon();
            if (winIcon != null) Icon = winIcon;

            var dock = new DockPanel { LastChildFill = true };

            // --- Editorial Masthead ---
            var headerWrap = new StackPanel { Margin = new Thickness(26, 20, 26, 0) };
            var hDock = new DockPanel();
            var leftStack = new StackPanel();
            leftStack.Children.Add(new TextBlock
            {
                Text = "策略自进化中心",
                FontSize = 20,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary
            });
            _headerMicro = WashiTheme.CreateMicroLabel("STRATEGY EVOLUTION · POLICY V1", WashiTheme.InkMuted);
            _headerMicro.Margin = new Thickness(0, 3, 0, 0);
            leftStack.Children.Add(_headerMicro);
            _headerSubtitle = new TextBlock
            {
                Foreground = WashiTheme.InkSecondary,
                FontSize = 12,
                Margin = new Thickness(0, 6, 0, 0)
            };
            leftStack.Children.Add(_headerSubtitle);
            leftStack.Children.Add(new Border
            {
                Width = 24,
                Height = 1.5,
                Background = WashiTheme.InkPrimary,
                HorizontalAlignment = HorizontalAlignment.Left,
                Margin = new Thickness(0, 10, 0, 0)
            });
            DockPanel.SetDock(leftStack, Dock.Left);
            hDock.Children.Add(leftStack);

            var rightBtns = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                HorizontalAlignment = HorizontalAlignment.Right,
                VerticalAlignment = VerticalAlignment.Top
            };
            _rollbackBtn = WashiTheme.CreatePaperButton("↩ 一键回滚", (s, e) =>
            {
                if (_onRollbackPolicy != null) _onRollbackPolicy();
            }, new Thickness(12, 6, 12, 6));
            _rollbackBtn.Margin = new Thickness(0, 0, 8, 0);

            _runBtn = WashiTheme.CreatePrimaryInkButton("立即运行体检", (s, e) =>
            {
                if (_onTriggerDiagnosis != null) _onTriggerDiagnosis();
            }, new Thickness(16, 6, 16, 6));

            rightBtns.Children.Add(_rollbackBtn);
            rightBtns.Children.Add(_runBtn);
            hDock.Children.Add(rightBtns);
            headerWrap.Children.Add(hDock);
            headerWrap.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 14, 0, 0)));
            DockPanel.SetDock(headerWrap, Dock.Top);
            dock.Children.Add(headerWrap);

            // --- Footer Bar ---
            var footerWrap = new StackPanel { Background = WashiTheme.SurfaceWashi };
            footerWrap.Children.Add(WashiTheme.CreateHairlineH(new Thickness(26, 0, 26, 0)));
            var fDock = new DockPanel { Margin = new Thickness(26, 11, 26, 15) };

            var clearBtn = WashiTheme.CreatePaperButton("清空本机学习记录", (s, e) =>
            {
                if (MessageBox.Show("确定清空本机保存的所有采纳统计与错题样本吗？（不影响当前已生效策略）", "清空确认",
                    MessageBoxButton.YesNo, MessageBoxImage.Question) == MessageBoxResult.Yes)
                {
                    if (_onClearTelemetry != null) _onClearTelemetry();
                }
            }, new Thickness(11, 5, 11, 5), WashiTheme.Danger, WashiTheme.Danger);
            DockPanel.SetDock(clearBtn, Dock.Left);
            fDock.Children.Add(clearBtn);

            var cfgBtn = WashiTheme.CreatePaperButton("切换体检模型 / 设置", (s, e) =>
            {
                if (_onOpenSettings != null) _onOpenSettings();
            }, new Thickness(12, 5, 12, 5));
            cfgBtn.HorizontalAlignment = HorizontalAlignment.Right;
            fDock.Children.Add(cfgBtn);
            footerWrap.Children.Add(fDock);
            DockPanel.SetDock(footerWrap, Dock.Bottom);
            dock.Children.Add(footerWrap);

            // --- Scroll Body ---
            var scroll = new ScrollViewer
            {
                VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                Padding = new Thickness(26, 16, 26, 18)
            };
            _contentRoot = new StackPanel();
            scroll.Content = _contentRoot;
            dock.Children.Add(scroll);

            Content = dock;
            RefreshView();
        }

        public void RefreshView()
        {
            var cfg = _getConfig();
            var policy = _getPolicy();
            var sum = _getSummary();
            var runs = _getRuns();
            bool running = _isRunningDiagnosis();
            string lastErr = _getLastError();

            string expertModel = cfg.EffectiveEvolutionModel();
            _headerMicro.Text = WashiTheme.SpaceOutUppercase("STRATEGY EVOLUTION · POLICY V" + policy.Version);
            _headerSubtitle.Text = string.Format("体检专家：{0}  ·  本地学习：{1}  ·  默认仅填入输入框",
                string.IsNullOrEmpty(expertModel) ? "(未配置)" : expertModel,
                cfg.EvolutionEnabled ? "已开启" : "已暂停（可在设置中开启）");

            _runBtn.IsEnabled = !running;
            _runBtn.Content = running ? "专家正在体检…" : "立即运行体检";
            _rollbackBtn.IsEnabled = PolicyStore.CanRollback(policy.Version);

            _contentRoot.Children.Clear();

            if (!cfg.EvolutionEnabled)
            {
                _contentRoot.Children.Add(CreateInkBanner("○ 本地自进化学习当前未开启，样本计数不会增长。点击右下角「切换体检模型 / 设置」勾上即可开始积累。",
                    WashiTheme.WarningBg, WashiTheme.Warning, WashiTheme.Warning));
            }
            if (sum.RegressionAlert)
            {
                _contentRoot.Children.Add(CreateInkBanner("✕ " + sum.RegressionMessage,
                    WashiTheme.DangerBg, WashiTheme.Danger, WashiTheme.Danger));
            }
            if (!string.IsNullOrWhiteSpace(lastErr))
            {
                _contentRoot.Children.Add(CreateInkBanner("○ 上次体检提示：" + lastErr,
                    WashiTheme.WarningBg, WashiTheme.Warning, WashiTheme.Warning));
            }

            // === 4-COLUMN EDITORIAL HAIRLINE METRICS + BAUHAUS WEIGHT GAUGE ===
            _contentRoot.Children.Add(BuildBauhausMetricsGrid(cfg, policy, sum));
            _contentRoot.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 18, 0, 18)));

            // === PENDING PROPOSAL PRINT CARD ===
            var pending = runs.FirstOrDefault(r => r.Status == "pending" && r.Proposal != null && r.Proposal.ShouldUpdate);
            if (pending != null)
            {
                _contentRoot.Children.Add(BuildPendingProposalCard(pending, policy));
                _contentRoot.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 18, 0, 18)));
            }

            // === 14-DAY VERSION SCOREBOARD (aligned with macOS VersionScore) ===
            if (sum.VersionScoreboard != null && sum.VersionScoreboard.Count > 0)
            {
                _contentRoot.Children.Add(BuildVersionScoreboardSection(sum.VersionScoreboard, policy.Version));
                _contentRoot.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 18, 0, 18)));
            }

            // === ACTIVE POLICY WITH BAUHAUS KEYWORD CAPSULES ===
            _contentRoot.Children.Add(BuildActivePolicySection(policy));
            _contentRoot.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 18, 0, 18)));

            // === SAMPLES (if any) ===
            if (sum.TopShortMisses.Count > 0 || sum.TopEditedHits.Count > 0)
            {
                _contentRoot.Children.Add(BuildSamplesSection(sum));
                _contentRoot.Children.Add(WashiTheme.CreateHairlineH(new Thickness(0, 18, 0, 18)));
            }

            // === HISTORY ===
            _contentRoot.Children.Add(BuildHistorySection(runs));
        }

        private Grid BuildBauhausMetricsGrid(AppConfig cfg, StrategyPolicy policy, TelemetrySummary sum)
        {
            var grid = new Grid();
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            int verifiedHits = sum.ExactHitCount + sum.EditedHitCount;
            int inScope = verifiedHits + sum.ShortMissCount;

            var curRow = (sum.VersionScoreboard != null)
                ? sum.VersionScoreboard.FirstOrDefault(r => r.Version == policy.Version)
                : null;
            int curInScope = curRow != null ? curRow.InScope : 0;
            int curImpr = curRow != null ? curRow.Impressions : 0;
            int minInScope = Math.Max(1, cfg.EvolutionMinInScopePerVersion);
            int minImpr = Math.Max(1, cfg.EvolutionMinImpressionsPerVersion);
            double evalRatio = Math.Max((double)curInScope / minInScope, (double)curImpr / minImpr);
            if (evalRatio > 1.0) evalRatio = 1.0;

            string hitSub = sum.ReactionHitCount > 0
                ? string.Format("核实 {0} · 错题 {1} · 表情 {2}", verifiedHits, sum.ShortMissCount, sum.ReactionHitCount)
                : string.Format("核实命中 {0} · 短句错题 {1}", verifiedHits, sum.ShortMissCount);

            AddGaugeColumn(grid, 0, "VERIFIED HIT", "短句核实命中率",
                inScope > 0 ? string.Format("{0:P0}", sum.ShortReplyHitRate) : "--",
                sum.ShortReplyHitRate,
                hitSub,
                sum.RegressionAlert ? WashiTheme.Danger : WashiTheme.InkPrimary);

            AddVertSep(grid, 1);

            string zeroSub = sum.SelectedUnverifiedCount > 0
                ? string.Format("直发 {0} · 微调 {1} · 未核实 {2}", sum.ExactHitCount, sum.EditedHitCount, sum.SelectedUnverifiedCount)
                : string.Format("直发 {0} · 微调 {1}", sum.ExactHitCount, sum.EditedHitCount);

            AddGaugeColumn(grid, 2, "ZERO-EDIT", "零改直发率",
                verifiedHits > 0 ? string.Format("{0:P0}", sum.ZeroEditHitRate) : "--",
                sum.ZeroEditHitRate,
                zeroSub,
                WashiTheme.InkPrimary);

            AddVertSep(grid, 3);

            AddGaugeColumn(grid, 4, "ESSAY SHIELD", "小作文隔离",
                string.Format("{0} 条", sum.LongFormIsolatedCount),
                sum.LongFormRatio,
                string.Format("长文占比 {0:P0} · 不回率 {1:P0}", sum.LongFormRatio, sum.NoReplyRate),
                WashiTheme.InkSecondary);

            AddVertSep(grid, 5);

            AddGaugeColumn(grid, 6, "EVAL GATE", "v" + policy.Version + " 体检进度",
                string.Format("{0}/{1}", curInScope, minInScope),
                evalRatio,
                string.Format("核对 {0}/{1} · 累计曝光 {2}", curImpr, minImpr, sum.TotalShown),
                WashiTheme.InkPrimary);

            return grid;
        }

        private StackPanel BuildVersionScoreboardSection(List<VersionScoreRow> rows, int activeVersion)
        {
            var stack = new StackPanel();
            stack.Children.Add(WashiTheme.CreateMicroLabel("VERSION SCOREBOARD · 14D", WashiTheme.InkMuted));
            stack.Children.Add(new TextBlock
            {
                Text = "近 14 天分版本成绩单",
                FontSize = 13.5,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary,
                Margin = new Thickness(0, 3, 0, 8)
            });

            foreach (var r in rows.Take(6))
            {
                string badgeText;
                Brush badgeFg;
                Brush badgeBg;
                switch (r.Conclusion)
                {
                    case "better":
                        badgeText = "改善";
                        badgeFg = WashiTheme.Success;
                        badgeBg = WashiTheme.SuccessBg;
                        break;
                    case "worse":
                        badgeText = "变差";
                        badgeFg = WashiTheme.Danger;
                        badgeBg = WashiTheme.DangerBg;
                        break;
                    case "flat":
                        badgeText = "持平";
                        badgeFg = WashiTheme.InkSecondary;
                        badgeBg = WashiTheme.SurfaceSand;
                        break;
                    case "modelChanged":
                        badgeText = "换模不比";
                        badgeFg = WashiTheme.Warning;
                        badgeBg = WashiTheme.WarningBg;
                        break;
                    default:
                        badgeText = "样本不足";
                        badgeFg = WashiTheme.InkMuted;
                        badgeBg = WashiTheme.SurfaceSand;
                        break;
                }

                var cardStack = new StackPanel();
                var topDock = new DockPanel { Margin = new Thickness(0, 0, 0, 4) };
                string verLabel = string.Format("v{0}{1}  ·  {2}",
                    r.Version,
                    r.Version == activeVersion ? " (当前)" : "",
                    string.IsNullOrEmpty(r.FirstSeenDate) ? "-" : r.FirstSeenDate);
                var verText = new TextBlock
                {
                    Text = verLabel,
                    FontFamily = WashiTheme.MonoFont,
                    FontSize = 12,
                    FontWeight = FontWeights.SemiBold,
                    Foreground = WashiTheme.InkPrimary,
                    VerticalAlignment = VerticalAlignment.Center
                };
                DockPanel.SetDock(verText, Dock.Left);
                topDock.Children.Add(verText);

                var badge = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Background = badgeBg,
                    Padding = new Thickness(8, 1.5, 8, 1.5),
                    HorizontalAlignment = HorizontalAlignment.Right,
                    Child = new TextBlock
                    {
                        Text = badgeText,
                        FontSize = 10.5,
                        FontWeight = FontWeights.SemiBold,
                        Foreground = badgeFg
                    }
                };
                topDock.Children.Add(badge);
                cardStack.Children.Add(topDock);

                string detail = string.Format("核对 {0} · 采纳 {1:P0} · 不回 {2:P0} · 核实命中 {3}/{4} · 未核实点选 {5} · 表情命中 {6} · 模型 {7}",
                    r.Impressions, r.AdoptionRate, r.NoReplyRate, r.VerifiedHits, r.InScope,
                    r.SelectedUnverified, r.ReactionHits,
                    string.IsNullOrEmpty(r.DominantModel) ? "-" : r.DominantModel);
                cardStack.Children.Add(new TextBlock
                {
                    Text = detail,
                    FontSize = 11.5,
                    Foreground = WashiTheme.InkSecondary,
                    TextWrapping = TextWrapping.Wrap
                });

                if (r.GateSuppressed != null && r.GateSuppressed.Count > 0)
                {
                    var gateStr = string.Join(" / ", r.GateSuppressed.Select(kv => kv.Key + ":" + kv.Value));
                    cardStack.Children.Add(new TextBlock
                    {
                        Text = "门控拦截：" + gateStr,
                        FontSize = 10.5,
                        Foreground = WashiTheme.InkMuted,
                        Margin = new Thickness(0, 2, 0, 0),
                        TextWrapping = TextWrapping.Wrap
                    });
                }

                stack.Children.Add(new Border
                {
                    Background = WashiTheme.SurfacePaperPure,
                    BorderBrush = r.Version == activeVersion ? WashiTheme.InkPrimary : WashiTheme.BorderHairline,
                    BorderThickness = new Thickness(r.Version == activeVersion ? 1.2 : 1.0),
                    CornerRadius = new CornerRadius(6),
                    Padding = new Thickness(11, 8, 11, 8),
                    Margin = new Thickness(0, 0, 0, 7),
                    Child = cardStack
                });
            }
            return stack;
        }

        private static void AddVertSep(Grid grid, int col)
        {
            var sep = WashiTheme.CreateHairlineV(new Thickness(10, 4, 10, 4));
            Grid.SetColumn(sep, col);
            grid.Children.Add(sep);
        }

        private static void AddGaugeColumn(Grid grid, int col, string micro, string title, string metricText, double ratio, string sub, Brush fillBrush)
        {
            var stack = new StackPanel();
            stack.Children.Add(WashiTheme.CreateMicroLabel(micro, WashiTheme.InkMuted));
            stack.Children.Add(new TextBlock
            {
                Text = title,
                FontSize = 11.5,
                Foreground = WashiTheme.InkSecondary,
                Margin = new Thickness(0, 2, 0, 7)
            });

            var gauge = WashiTheme.CreateCapsuleGauge(ratio, 118, 10, fillBrush);
            gauge.HorizontalAlignment = HorizontalAlignment.Left;
            stack.Children.Add(gauge);

            stack.Children.Add(new TextBlock
            {
                Text = metricText,
                FontFamily = WashiTheme.MonoFont,
                FontSize = 20,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary,
                Margin = new Thickness(0, 6, 0, 2)
            });
            stack.Children.Add(new TextBlock
            {
                Text = sub,
                FontSize = 10.5,
                Foreground = WashiTheme.InkMuted,
                TextWrapping = TextWrapping.Wrap
            });

            Grid.SetColumn(stack, col);
            grid.Children.Add(stack);
        }

        private Border BuildPendingProposalCard(EvolutionRunRecord run, StrategyPolicy currentPolicy)
        {
            var review = StrategyProposalValidator.Validate(run.Proposal, currentPolicy, true);

            var stack = new StackPanel();
            var topRow = new DockPanel { Margin = new Thickness(0, 0, 0, 8) };
            var micro = WashiTheme.CreateMicroLabel("PENDING PROPOSAL · #" + run.RunId + " · " + run.Proposal.Confidence, WashiTheme.InkPrimary);
            DockPanel.SetDock(micro, Dock.Left);
            topRow.Children.Add(micro);
            var modelBadge = new TextBlock
            {
                Text = run.ExpertModel,
                FontFamily = WashiTheme.MonoFont,
                FontSize = 11,
                Foreground = WashiTheme.InkMuted,
                HorizontalAlignment = HorizontalAlignment.Right
            };
            topRow.Children.Add(modelBadge);
            stack.Children.Add(topRow);

            stack.Children.Add(new TextBlock
            {
                Text = run.OverallDiagnosis,
                TextWrapping = TextWrapping.Wrap,
                FontSize = 13,
                FontWeight = FontWeights.SemiBold,
                Foreground = WashiTheme.InkPrimary,
                Margin = new Thickness(0, 0, 0, 5)
            });

            if (!string.IsNullOrWhiteSpace(run.Proposal.Rationale))
            {
                stack.Children.Add(new TextBlock
                {
                    Text = "调优依据：" + run.Proposal.Rationale,
                    TextWrapping = TextWrapping.Wrap,
                    FontSize = 12,
                    Foreground = WashiTheme.InkSecondary,
                    Margin = new Thickness(0, 0, 0, 8)
                });
            }

            if (review.Differences != null && review.Differences.Count > 0)
            {
                var diffLines = review.Differences.Select(d => "• " + d).ToList();
                var box = new Border
                {
                    Background = WashiTheme.SurfaceSand,
                    CornerRadius = new CornerRadius(6),
                    Padding = new Thickness(12, 9, 12, 9),
                    Margin = new Thickness(0, 0, 0, 10),
                    Child = new TextBlock
                    {
                        Text = string.Join(Environment.NewLine, diffLines),
                        TextWrapping = TextWrapping.Wrap,
                        FontSize = 12,
                        Foreground = WashiTheme.InkPrimary,
                        LineHeight = 20
                    }
                };
                stack.Children.Add(box);
            }

            if (!review.Valid)
            {
                string errText = "✕ 确定性校验未通过，已锁定批准（请忽略此提案或重新体检）：" + Environment.NewLine
                    + string.Join(Environment.NewLine, review.Errors.Select(e => "  • " + e));
                stack.Children.Add(CreateInkBanner(errText, WashiTheme.DangerBg, WashiTheme.Danger, WashiTheme.Danger));
            }

            var btnRow = new StackPanel { Orientation = Orientation.Horizontal };
            var approveBtn = WashiTheme.CreatePrimaryInkButton("批准并热更新策略", (s, e) =>
            {
                if (_onApproveProposal != null) _onApproveProposal(run);
            }, new Thickness(16, 6, 16, 6));
            approveBtn.Margin = new Thickness(0, 0, 8, 0);
            if (!review.Valid)
            {
                approveBtn.IsEnabled = false;
                approveBtn.Opacity = 0.45;
            }

            var rejectBtn = WashiTheme.CreateGhostButton("忽略此提案", (s, e) =>
            {
                if (_onRejectProposal != null) _onRejectProposal(run);
            });
            btnRow.Children.Add(approveBtn);
            btnRow.Children.Add(rejectBtn);
            stack.Children.Add(btnRow);

            return new Border
            {
                Background = WashiTheme.SurfacePaperPure,
                BorderBrush = review.Valid ? WashiTheme.InkPrimary : WashiTheme.Danger,
                BorderThickness = new Thickness(1.25),
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(16, 14, 16, 14),
                SnapsToDevicePixels = true,
                Child = stack
            };
        }

        private StackPanel BuildActivePolicySection(StrategyPolicy p)
        {
            var stack = new StackPanel();
            stack.Children.Add(WashiTheme.CreateMicroLabel("ACTIVE POLICY · V" + p.Version, WashiTheme.InkMuted));
            stack.Children.Add(new TextBlock
            {
                Text = "当前生效策略（" + p.LastRationale + "）",
                FontSize = 14,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary,
                Margin = new Thickness(0, 3, 0, 10)
            });

            // Bauhaus Keyword Capsule Pills (1:1 inspired by reference KEYWORDS)
            var pillRow = new WrapPanel { Margin = new Thickness(0, 0, 0, 10) };
            pillRow.Children.Add(CreateKeywordPill("字数上限 " + p.MaxReplyChars + " / 35"));
            pillRow.Children.Add(CreateKeywordPill("上下文 " + p.MaxContextMessages + " 条"));
            pillRow.Children.Add(CreateKeywordPill("冷却 " + p.CooldownSeconds + "s"));
            pillRow.Children.Add(CreateKeywordPill(p.QuietModeEnabled
                ? string.Format("自动安静 关{0}/无视{1}", p.QuietAfterDismisses, p.QuietAfterIgnores)
                : "自动安静 关"));
            pillRow.Children.Add(CreateKeywordPill(p.SuppressInGroupUnlessMentioned ? "群聊仅@触发" : "群聊全触发"));
            pillRow.Children.Add(CreateKeywordPill(p.ReactionEnabled
                ? string.Format("表情水滴 Top-{0} ({1})", p.MaxReactions, p.ReactionSensitivity)
                : "表情水滴 关"));
            foreach (var intent in (p.IntentPresets ?? new List<string>()).Take(4))
            {
                pillRow.Children.Add(CreateKeywordPill("意图 · " + intent));
            }
            stack.Children.Add(pillRow);

            var lines = new List<string>();
            if (p.AvoidPhrases != null && p.AvoidPhrases.Count > 0)
                lines.Add("禁用套话：" + string.Join("、", p.AvoidPhrases.Take(6)));
            if (p.ExtraStyleSamples != null && p.ExtraStyleSamples.Count > 0)
                lines.Add("真实口吻沉淀：" + string.Join(" / ", p.ExtraStyleSamples.Take(5)));
            if (p.PerChatOverrides != null && p.PerChatOverrides.Count > 0)
                lines.Add("单群定制：" + string.Join("；", p.PerChatOverrides.Take(4).Select(o => o.ChatName + "(" + (o.ToneNote ?? "") + ")")));

            if (lines.Count > 0)
            {
                stack.Children.Add(new TextBlock
                {
                    Text = string.Join(Environment.NewLine, lines),
                    TextWrapping = TextWrapping.Wrap,
                    FontSize = 12,
                    Foreground = WashiTheme.InkSecondary,
                    LineHeight = 20
                });
            }
            return stack;
        }

        private static Border CreateKeywordPill(string text)
        {
            return new Border
            {
                CornerRadius = new CornerRadius(12),
                Background = WashiTheme.SurfacePaperPure,
                BorderBrush = WashiTheme.InkSecondary,
                BorderThickness = new Thickness(1),
                Padding = new Thickness(10, 3, 10, 3),
                Margin = new Thickness(0, 0, 6, 6),
                SnapsToDevicePixels = true,
                Child = new TextBlock
                {
                    Text = text,
                    FontSize = 11.5,
                    Foreground = WashiTheme.InkPrimary
                }
            };
        }

        private StackPanel BuildSamplesSection(TelemetrySummary sum)
        {
            var stack = new StackPanel();
            stack.Children.Add(WashiTheme.CreateMicroLabel("HIGH-SIGNAL SAMPLES", WashiTheme.InkMuted));
            stack.Children.Add(new TextBlock
            {
                Text = "近期错题与口吻微调样本（已隔离 >40 字小作文）",
                FontSize = 13.5,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary,
                Margin = new Thickness(0, 3, 0, 8)
            });

            var lines = new List<string>();
            foreach (var e in sum.TopEditedHits.Take(3))
                lines.Add(string.Format("• [微调 · {0}] AI「{1}」 → 你改为「{2}」", Shorten(e.ChatName, 12), Shorten(e.ChosenText, 18), Shorten(e.ActualSentText, 24)));
            foreach (var e in sum.TopShortMisses.Take(3))
                lines.Add(string.Format("• [错题 · {0}] 你手打了「{1}」", Shorten(e.ChatName, 12), Shorten(e.ActualSentText, 28)));

            stack.Children.Add(new TextBlock
            {
                Text = string.Join(Environment.NewLine, lines),
                TextWrapping = TextWrapping.Wrap,
                FontSize = 12,
                Foreground = WashiTheme.InkSecondary,
                LineHeight = 21
            });
            return stack;
        }

        private StackPanel BuildHistorySection(List<EvolutionRunRecord> runs)
        {
            var stack = new StackPanel();
            stack.Children.Add(WashiTheme.CreateMicroLabel("DIAGNOSIS LOG", WashiTheme.InkMuted));
            stack.Children.Add(new TextBlock
            {
                Text = "策略专家体检历史",
                FontSize = 13.5,
                FontWeight = FontWeights.Bold,
                Foreground = WashiTheme.InkPrimary,
                Margin = new Thickness(0, 3, 0, 8)
            });

            if (runs == null || runs.Count == 0)
            {
                stack.Children.Add(new TextBlock
                {
                    Text = "暂无体检记录。平时在飞书使用几次预测并发送消息后，点击右上角「立即运行体检」即可生成策略调优报告。",
                    TextWrapping = TextWrapping.Wrap,
                    FontSize = 12,
                    Foreground = WashiTheme.InkMuted
                });
            }
            else
            {
                foreach (var r in runs.Take(6))
                {
                    string statusTag = r.Status == "approved" ? "已批准" : (r.Status == "pending" ? "待审批" : (r.Status == "rejected" ? "已忽略" : "维持当前版"));
                    var item = new Border
                    {
                        Background = WashiTheme.SurfacePaperPure,
                        BorderBrush = WashiTheme.BorderHairline,
                        BorderThickness = new Thickness(1),
                        CornerRadius = new CornerRadius(6),
                        Padding = new Thickness(11, 8, 11, 8),
                        Margin = new Thickness(0, 0, 0, 7),
                        Child = new TextBlock
                        {
                            Text = string.Format("{0}  ·  #{1}  ·  {2} ({3}ms, {4}样本)  ·  [{5}]\n{6}",
                                r.CreatedAt, r.RunId, r.ExpertModel, r.ElapsedMs, r.SampleCount, statusTag, r.OverallDiagnosis),
                            TextWrapping = TextWrapping.Wrap,
                            FontSize = 11.8,
                            Foreground = WashiTheme.InkSecondary,
                            LineHeight = 19
                        }
                    };
                    stack.Children.Add(item);
                }
            }
            return stack;
        }

        private static Border CreateInkBanner(string text, Brush bg, Brush border, Brush fg)
        {
            return new Border
            {
                Background = bg,
                BorderBrush = border,
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(6),
                Padding = new Thickness(12, 8, 12, 8),
                Margin = new Thickness(0, 0, 0, 12),
                Child = new TextBlock { Text = text, Foreground = fg, FontSize = 12, TextWrapping = TextWrapping.Wrap }
            };
        }

        private static string Shorten(string s, int max)
        {
            s = (s ?? "").Trim();
            return s.Length > max ? s.Substring(0, max) + "…" : s;
        }
    }
}
