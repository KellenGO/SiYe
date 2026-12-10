import { useEffect, useMemo, useRef, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { Brain, Check, ChevronLeft, ChevronRight, Loader2, Settings, Zap } from "lucide-react";
import { toast } from "sonner";
import { useTranslation } from "react-i18next";
import { AI_CONFIG_QUERY_KEY } from "@/hooks/useAiMode";
import {
  activateAiProfile,
  extractAiError,
  updateAiProfile,
  type AiConfigPublic,
  type AiProfilePublic,
} from "@/lib/aiApi";

interface AiComposerModelMenuProps {
  config: AiConfigPublic | undefined;
  disabled: boolean;
  onConfigPendingChange: (pending: boolean) => void;
  onOpenSettings: () => void;
}

type EffortValue = "" | "low" | "medium" | "high";

const EFFORT_OPTIONS: { value: EffortValue; labelKey: string }[] = [
  { value: "", labelKey: "ai.effortShortDefault" },
  { value: "low", labelKey: "ai.effortShortLow" },
  { value: "medium", labelKey: "ai.effortShortMedium" },
  { value: "high", labelKey: "ai.effortShortHigh" },
];

function effortToIndex(value: string | undefined): number {
  const idx = EFFORT_OPTIONS.findIndex((o) => o.value === (value || ""));
  return idx >= 0 ? idx : 0;
}

function quickModelsForEndpoint(baseUrl: string, currentModel: string): string[] {
  const lower = (baseUrl || "").toLowerCase();
  let list: string[] = [];
  if (lower.includes("deepseek.com")) {
    list = ["deepseek-chat", "deepseek-reasoner"];
  } else if (lower.includes("generativelanguage.googleapis.com")) {
    list = ["gemini-2.5-flash", "gemini-2.5-pro"];
  } else if (lower.includes("openai.com")) {
    list = ["gpt-4o-mini", "gpt-4o", "o3-mini"];
  }
  if (currentModel && !list.includes(currentModel)) {
    return [currentModel, ...list];
  }
  return list;
}

export function AiComposerModelMenu({ config, disabled, onConfigPendingChange, onOpenSettings }: AiComposerModelMenuProps) {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const [open, setOpen] = useState(false);
  const [view, setView] = useState<"effort" | "models">("effort");
  const [busy, setBusy] = useState(false);
  const [previewIndex, setPreviewIndex] = useState<number | null>(null);
  const wrapRef = useRef<HTMLDivElement>(null);
  const commitTimerRef = useRef<number | null>(null);

  const savedProfiles = useMemo(() => config?.profiles ?? [], [config?.profiles]);
  const activeProfile: AiProfilePublic | null = useMemo(() => {
    if (!savedProfiles.length) return null;
    return (
      savedProfiles.find((p) => p.is_active) ||
      savedProfiles.find((p) => p.id === config?.active_id) ||
      savedProfiles[0]
    );
  }, [savedProfiles, config?.active_id]);

  const [modelDraft, setModelDraft] = useState(activeProfile?.model || "");

  useEffect(() => {
    setModelDraft(activeProfile?.model || "");
  }, [activeProfile?.id, activeProfile?.model]);

  useEffect(() => {
    return () => {
      if (commitTimerRef.current !== null) {
        window.clearTimeout(commitTimerRef.current);
      }
    };
  }, []);

  useEffect(() => {
    if (!open) return;
    const onMouseDown = (event: MouseEvent) => {
      if (wrapRef.current && !wrapRef.current.contains(event.target as Node)) {
        setOpen(false);
      }
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        if (view === "models") {
          setView("effort");
        } else {
          setOpen(false);
        }
      }
    };
    document.addEventListener("mousedown", onMouseDown);
    document.addEventListener("keydown", onKeyDown);
    return () => {
      document.removeEventListener("mousedown", onMouseDown);
      document.removeEventListener("keydown", onKeyDown);
    };
  }, [open, view]);

  if (!activeProfile) {
    return (
      <button
        type="button"
        className="ai-composer-model-btn is-unconfigured"
        onClick={onOpenSettings}
      >
        <Settings className="w-3.5 h-3.5 flex-shrink-0" />
        <span>{t("ai.goConfigure")}</span>
      </button>
    );
  }

  const savedIndex = effortToIndex(activeProfile.reasoning_effort);
  const displayIndex = previewIndex !== null ? previewIndex : savedIndex;
  const displayOption = EFFORT_OPTIONS[displayIndex] || EFFORT_OPTIONS[0];
  const quickModels = quickModelsForEndpoint(activeProfile.base_url, activeProfile.model);
  const modelControlsDisabled = disabled || busy || previewIndex !== null;

  const setSaving = (saving: boolean) => {
    setBusy(saving);
    onConfigPendingChange(saving);
  };

  const toggleOpen = () => {
    if (!open) {
      setView("effort");
    }
    setOpen((v) => !v);
  };

  const handleActivate = async (profileId: string) => {
    if (!profileId || profileId === activeProfile.id || modelControlsDisabled) return;
    setSaving(true);
    try {
      const next = await activateAiProfile(profileId);
      queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
      toast.success(t("ai.activated"));
    } catch (err) {
      toast.error(extractAiError(err));
    } finally {
      setSaving(false);
    }
  };

  const handleApplyModel = async (targetModel: string, returnToEffort = false) => {
    const trimmed = targetModel.trim();
    if (!trimmed || modelControlsDisabled) return;
    if (trimmed === activeProfile.model) {
      if (returnToEffort) setView("effort");
      return;
    }
    setSaving(true);
    try {
      const next = await updateAiProfile(activeProfile.id, {
        name: activeProfile.name,
        base_url: activeProfile.base_url,
        model: trimmed,
        reasoning_effort: activeProfile.reasoning_effort || "",
      });
      queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
      setModelDraft(trimmed);
      toast.success(t("ai.modelSwitched", { model: trimmed }));
      if (returnToEffort) setView("effort");
    } catch (err) {
      toast.error(extractAiError(err, t("ai.saveFailed")));
    } finally {
      setSaving(false);
    }
  };

  const commitEffortIndex = async (idx: number) => {
    const clamped = Math.max(0, Math.min(3, idx));
    const opt = EFFORT_OPTIONS[clamped];
    if (opt.value === (activeProfile.reasoning_effort || "")) {
      setPreviewIndex(null);
      onConfigPendingChange(false);
      return;
    }
    setSaving(true);
    try {
      const next = await updateAiProfile(activeProfile.id, {
        name: activeProfile.name,
        base_url: activeProfile.base_url,
        model: activeProfile.model,
        reasoning_effort: opt.value,
      });
      queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
      toast.success(t("ai.effortUpdated", { effort: t(opt.labelKey) }));
    } catch (err) {
      toast.error(extractAiError(err, t("ai.saveFailed")));
    } finally {
      setPreviewIndex(null);
      setSaving(false);
    }
  };

  const scheduleEffortCommit = (idx: number) => {
    setPreviewIndex(idx);
    onConfigPendingChange(true);
    if (commitTimerRef.current !== null) {
      window.clearTimeout(commitTimerRef.current);
    }
    commitTimerRef.current = window.setTimeout(() => {
      commitTimerRef.current = null;
      void commitEffortIndex(idx);
    }, 120);
  };

  const pctDenominator = EFFORT_OPTIONS.length - 1;
  const ratio = displayIndex / pctDenominator;
  const fillWidth = `calc(30px + (100% - 30px) * ${ratio})`;
  const thumbLeft = `calc(15px + (100% - 30px) * ${ratio})`;

  return (
    <div className="ai-model-menu-wrap" ref={wrapRef}>
      <button
        type="button"
        className={`ai-composer-model-btn ${open ? "is-open" : ""}`}
        aria-haspopup="dialog"
        aria-expanded={open}
        aria-label={t("ai.quickConfigTitle")}
        title={`${activeProfile.name} · ${activeProfile.model}（${t(displayOption.labelKey)}）`}
        disabled={disabled}
        onClick={toggleOpen}
      >
        {busy && <Loader2 className="w-3 h-3 animate-spin flex-shrink-0" />}
        <span className="ai-composer-model-name">{activeProfile.model}</span>
        <span className="ai-composer-model-effort">{t(displayOption.labelKey)}</span>
      </button>

      {open && (
        <div
          className={`ai-model-popover ${view === "models" ? "is-models" : "is-effort"}`}
          role="dialog"
          aria-label={view === "models" ? t("ai.selectModelTitle") : t("ai.quickConfigTitle")}
        >
          {view === "effort" ? (
            <div className="ai-codex-effort-panel">
              <div className="ai-codex-effort-head">
                <button
                  type="button"
                  className="ai-codex-end-icon"
                  title={t("ai.effortShortDefault")}
                  aria-label={t("ai.effortShortDefault")}
                  disabled={busy || disabled}
                  onClick={() => scheduleEffortCommit(0)}
                >
                  <Zap className="w-3.5 h-3.5" />
                </button>

                <div className="ai-codex-effort-center">
                  <div className="ai-codex-effort-label">{t(displayOption.labelKey)}</div>
                  <button
                    type="button"
                    className="ai-codex-model-trigger"
                    onClick={() => setView("models")}
                  >
                    <span className="truncate">{activeProfile.model}</span>
                    <ChevronRight className="w-3.5 h-3.5 flex-shrink-0" />
                  </button>
                </div>

                <button
                  type="button"
                  className="ai-codex-end-icon"
                  title={t("ai.effortShortHigh")}
                  aria-label={t("ai.effortShortHigh")}
                  disabled={busy || disabled}
                  onClick={() => scheduleEffortCommit(3)}
                >
                  <Brain className="w-3.5 h-3.5" />
                </button>
              </div>

              <div className="ai-codex-slider">
                <div className="ai-codex-slider-track">
                  <div className="ai-codex-slider-fill" style={{ width: fillWidth }} />
                  {EFFORT_OPTIONS.map((opt, idx) => (
                    <span
                      key={opt.value || "default"}
                      className={`ai-codex-slider-dot ${idx <= displayIndex ? "is-filled" : ""}`}
                      style={{ left: `calc(15px + (100% - 30px) * ${idx / pctDenominator})` }}
                      aria-hidden="true"
                    />
                  ))}
                  <div className="ai-codex-slider-thumb" style={{ left: thumbLeft }} aria-hidden="true" />
                </div>
                <input
                  type="range"
                  min={0}
                  max={pctDenominator}
                  step={1}
                  value={displayIndex}
                  disabled={busy || disabled}
                  aria-label={t("ai.reasoningSection")}
                  className="ai-codex-slider-input"
                  onChange={(e) => scheduleEffortCommit(Number(e.target.value))}
                />
              </div>
            </div>
          ) : (
            <div className="ai-codex-models-panel">
              <div className="ai-codex-models-head">
                <button
                  type="button"
                  className="ai-codex-models-back"
                  onClick={() => setView("effort")}
                >
                  <ChevronLeft className="w-3.5 h-3.5" />
                  <span>{t("ai.selectModelTitle")}</span>
                </button>
                <button
                  type="button"
                  className="ai-codex-models-gear"
                  title={t("ai.manageKeysLink")}
                  aria-label={t("ai.manageKeysLink")}
                  disabled={modelControlsDisabled}
                  onClick={() => {
                    setOpen(false);
                    onOpenSettings();
                  }}
                >
                  <Settings className="w-3.5 h-3.5" />
                </button>
              </div>

              {savedProfiles.length > 1 && (
                <div className="ai-codex-list-group">
                  <div className="ai-codex-list-caption">{t("ai.savedProfileSection")}</div>
                  <div className="ai-codex-list">
                    {savedProfiles.map((profile) => {
                      const isActive = profile.id === activeProfile.id;
                      return (
                        <button
                          key={profile.id}
                          type="button"
                          className={`ai-codex-list-item ${isActive ? "is-active" : ""}`}
                          disabled={modelControlsDisabled}
                          onClick={() => void handleActivate(profile.id)}
                        >
                          <span className="truncate">{profile.name}</span>
                          {isActive && <Check className="w-3.5 h-3.5 flex-shrink-0 ai-popover-check" />}
                        </button>
                      );
                    })}
                  </div>
                </div>
              )}

              <div className="ai-codex-list-group">
                <div className="ai-codex-list-caption">{t("ai.recommendedModels")}</div>
                <div className="ai-codex-list">
                  {quickModels.map((presetModel) => {
                    const isCurrent = activeProfile.model === presetModel;
                    return (
                      <button
                        key={presetModel}
                        type="button"
                        className={`ai-codex-list-item ${isCurrent ? "is-active" : ""}`}
                        disabled={modelControlsDisabled}
                        onClick={() => void handleApplyModel(presetModel, true)}
                      >
                        <span className="truncate">{presetModel}</span>
                        {isCurrent && <Check className="w-3.5 h-3.5 flex-shrink-0 ai-popover-check" />}
                      </button>
                    );
                  })}
                </div>
              </div>

              <div className="ai-codex-custom-model">
                <div className="ai-codex-list-caption">{t("ai.customModelLabel")}</div>
                <div className="ai-popover-model-input-row">
                  <input
                    type="text"
                    className="field ai-popover-model-input"
                    value={modelDraft}
                    maxLength={200}
                    disabled={modelControlsDisabled}
                    placeholder={t("ai.quickModelPlaceholder")}
                    onChange={(e) => setModelDraft(e.target.value)}
                    onKeyDown={(e) => {
                      if (e.key === "Enter" && !e.nativeEvent.isComposing) {
                        e.preventDefault();
                        e.stopPropagation();
                        void handleApplyModel(modelDraft, true);
                      }
                    }}
                  />
                  <button
                    type="button"
                    className="btn small"
                    disabled={modelControlsDisabled || !modelDraft.trim() || modelDraft.trim() === activeProfile.model}
                    onClick={() => void handleApplyModel(modelDraft, true)}
                  >
                    {t("ai.applyModel")}
                  </button>
                </div>
              </div>

              <button
                type="button"
                className="ai-popover-footer-btn"
                disabled={modelControlsDisabled}
                onClick={() => {
                  setOpen(false);
                  onOpenSettings();
                }}
              >
                <Settings className="w-3.5 h-3.5" />
                <span>{t("ai.manageKeysLink")}</span>
              </button>
            </div>
          )}
        </div>
      )}
    </div>
  );
}
