import { useEffect, useMemo, useRef, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { Check, ChevronUp, Cpu, Loader2, Settings } from "lucide-react";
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
  onOpenSettings: () => void;
}

const EFFORT_OPTIONS: { value: "" | "low" | "medium" | "high"; labelKey: string }[] = [
  { value: "", labelKey: "ai.effortShortDefault" },
  { value: "low", labelKey: "ai.effortShortLow" },
  { value: "medium", labelKey: "ai.effortShortMedium" },
  { value: "high", labelKey: "ai.effortShortHigh" },
];

function quickModelsForEndpoint(baseUrl: string): string[] {
  const lower = (baseUrl || "").toLowerCase();
  if (lower.includes("deepseek.com")) {
    return ["deepseek-chat", "deepseek-reasoner"];
  }
  if (lower.includes("generativelanguage.googleapis.com")) {
    return ["gemini-2.5-flash", "gemini-2.5-pro"];
  }
  if (lower.includes("openai.com")) {
    return ["gpt-4o-mini", "gpt-4o", "o3-mini"];
  }
  return [];
}

export function AiComposerModelMenu({ config, disabled, onOpenSettings }: AiComposerModelMenuProps) {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const [open, setOpen] = useState(false);
  const [busy, setBusy] = useState(false);
  const wrapRef = useRef<HTMLDivElement>(null);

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
    if (!open) return;
    const onMouseDown = (event: MouseEvent) => {
      if (wrapRef.current && !wrapRef.current.contains(event.target as Node)) {
        setOpen(false);
      }
    };
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") {
        setOpen(false);
      }
    };
    document.addEventListener("mousedown", onMouseDown);
    document.addEventListener("keydown", onKeyDown);
    return () => {
      document.removeEventListener("mousedown", onMouseDown);
      document.removeEventListener("keydown", onKeyDown);
    };
  }, [open]);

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

  const quickModels = quickModelsForEndpoint(activeProfile.base_url);
  const activeEffort = activeProfile.reasoning_effort || "";
  const effortOption = EFFORT_OPTIONS.find((opt) => opt.value === activeEffort);

  const handleActivate = async (profileId: string) => {
    if (!profileId || profileId === activeProfile.id || busy || disabled) return;
    setBusy(true);
    try {
      const next = await activateAiProfile(profileId);
      queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
      toast.success(t("ai.activated"));
    } catch (err) {
      toast.error(extractAiError(err));
    } finally {
      setBusy(false);
    }
  };

  const handleApplyModel = async (targetModel: string) => {
    const trimmed = targetModel.trim();
    if (!trimmed || trimmed === activeProfile.model || busy || disabled) return;
    setBusy(true);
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
    } catch (err) {
      toast.error(extractAiError(err, t("ai.saveFailed")));
    } finally {
      setBusy(false);
    }
  };

  const handleSetEffort = async (nextEffort: "" | "low" | "medium" | "high") => {
    if (nextEffort === activeEffort || busy || disabled) return;
    setBusy(true);
    try {
      const next = await updateAiProfile(activeProfile.id, {
        name: activeProfile.name,
        base_url: activeProfile.base_url,
        model: activeProfile.model,
        reasoning_effort: nextEffort,
      });
      queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
      const opt = EFFORT_OPTIONS.find((o) => o.value === nextEffort);
      toast.success(t("ai.effortUpdated", { effort: opt ? t(opt.labelKey) : nextEffort }));
    } catch (err) {
      toast.error(extractAiError(err, t("ai.saveFailed")));
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="ai-model-menu-wrap" ref={wrapRef}>
      <button
        type="button"
        className={`ai-composer-model-btn ${open ? "is-open" : ""}`}
        aria-haspopup="dialog"
        aria-expanded={open}
        aria-label={t("ai.quickConfigTitle")}
        title={t("ai.quickConfigTitle")}
        disabled={disabled}
        onClick={() => setOpen((v) => !v)}
      >
        {busy ? (
          <Loader2 className="w-3.5 h-3.5 animate-spin flex-shrink-0" />
        ) : (
          <Cpu className="w-3.5 h-3.5 flex-shrink-0" />
        )}
        <span className="truncate">
          {activeProfile.name} · {activeProfile.model}
        </span>
        {activeEffort && effortOption && (
          <span className="ai-effort-tag">{t(effortOption.labelKey)}</span>
        )}
        <ChevronUp className={`ai-model-chevron w-3.5 h-3.5 flex-shrink-0 ${open ? "is-open" : ""}`} />
      </button>

      {open && (
        <div
          className="ai-model-popover"
          role="dialog"
          aria-label={t("ai.quickConfigTitle")}
        >
          {savedProfiles.length > 0 && (
            <div className="ai-model-popover-section">
              <div className="ai-model-popover-label">{t("ai.savedProfileSection")}</div>
              <div className="ai-popover-profile-list">
                {savedProfiles.map((profile) => {
                  const isActive = profile.id === activeProfile.id;
                  return (
                    <button
                      key={profile.id}
                      type="button"
                      className={`ai-popover-profile-item ${isActive ? "is-active" : ""}`}
                      disabled={busy || disabled}
                      onClick={() => void handleActivate(profile.id)}
                    >
                      <span className="ai-popover-profile-name">{profile.name}</span>
                      <span className="ai-popover-profile-model">{profile.model}</span>
                      {isActive && <Check className="w-3.5 h-3.5 flex-shrink-0 ai-popover-check" />}
                    </button>
                  );
                })}
              </div>
            </div>
          )}

          <div className="ai-model-popover-section">
            <div className="ai-model-popover-label">{t("ai.quickModelSection")}</div>
            {quickModels.length > 0 && (
              <div className="ai-popover-model-chips">
                {quickModels.map((presetModel) => (
                  <button
                    key={presetModel}
                    type="button"
                    className={`ai-popover-model-chip ${activeProfile.model === presetModel ? "is-active" : ""}`}
                    disabled={busy || disabled}
                    onClick={() => void handleApplyModel(presetModel)}
                  >
                    {presetModel}
                  </button>
                ))}
              </div>
            )}
            <div className="ai-popover-model-input-row">
              <input
                type="text"
                className="field ai-popover-model-input"
                value={modelDraft}
                maxLength={200}
                disabled={busy || disabled}
                placeholder={t("ai.quickModelPlaceholder")}
                onChange={(e) => setModelDraft(e.target.value)}
                onKeyDown={(e) => {
                  if (e.key === "Enter" && !e.nativeEvent.isComposing) {
                    e.preventDefault();
                    e.stopPropagation();
                    void handleApplyModel(modelDraft);
                  }
                }}
              />
              <button
                type="button"
                className="btn small"
                disabled={busy || disabled || !modelDraft.trim() || modelDraft.trim() === activeProfile.model}
                onClick={() => void handleApplyModel(modelDraft)}
              >
                {t("ai.applyModel")}
              </button>
            </div>
          </div>

          <div className="ai-model-popover-section">
            <div className="ai-model-popover-label">{t("ai.reasoningSection")}</div>
            <div className="ai-effort-segmented" role="group" aria-label={t("ai.reasoningSection")}>
              {EFFORT_OPTIONS.map((opt) => (
                <button
                  key={opt.value || "default"}
                  type="button"
                  className={`ai-effort-btn ${activeEffort === opt.value ? "is-active" : ""}`}
                  aria-pressed={activeEffort === opt.value}
                  disabled={busy || disabled}
                  onClick={() => void handleSetEffort(opt.value)}
                >
                  {t(opt.labelKey)}
                </button>
              ))}
            </div>
          </div>

          <button
            type="button"
            className="ai-popover-footer-btn"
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
  );
}
