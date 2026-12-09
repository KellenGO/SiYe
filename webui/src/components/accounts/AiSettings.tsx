import { useEffect, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { Check, Loader2, Sparkles, Trash2 } from "lucide-react";
import { toast } from "sonner";
import { useTranslation } from "react-i18next";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { AI_CONFIG_QUERY_KEY, useAiConfig } from "@/hooks/useAiMode";
import { clearAiConfig, extractAiError, saveAiConfig, testAiConfig } from "@/lib/aiApi";

const PRESETS = [
  { id: "deepseek", label: "DeepSeek", baseUrl: "https://api.deepseek.com/v1", model: "deepseek-chat" },
  { id: "gemini", label: "Gemini", baseUrl: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash" },
  { id: "openai", label: "OpenAI", baseUrl: "https://api.openai.com/v1", model: "gpt-4o-mini" },
] as const;

export function AiSettings() {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const { data: config, isLoading } = useAiConfig();

  const [baseUrl, setBaseUrl] = useState("https://api.deepseek.com/v1");
  const [model, setModel] = useState("deepseek-chat");
  const [apiKey, setApiKey] = useState("");
  const [reasoningEffort, setReasoningEffort] = useState("");
  const [saving, setSaving] = useState(false);
  const [testing, setTesting] = useState(false);
  const [clearing, setClearing] = useState(false);
  const [confirmClear, setConfirmClear] = useState(false);
  const [feedback, setFeedback] = useState<{ kind: "ok" | "error"; text: string } | null>(null);

  useEffect(() => {
    if (!config) return;
    setBaseUrl(config.base_url);
    setModel(config.model);
    setReasoningEffort(config.reasoning_effort || "");
  }, [config]);

  const applyPreset = (preset: (typeof PRESETS)[number]) => {
    setBaseUrl(preset.baseUrl);
    setModel(preset.model);
    setFeedback(null);
  };

  const handleSave = async () => {
    setSaving(true);
    setFeedback(null);
    try {
      const next = await saveAiConfig({
        base_url: baseUrl,
        model,
        api_key: apiKey.trim() || undefined,
        reasoning_effort: reasoningEffort,
      });
      queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
      setApiKey("");
      setFeedback({ kind: "ok", text: t("ai.configSaved") });
      toast.success(t("ai.configSaved"));
    } catch (err) {
      setFeedback({ kind: "error", text: extractAiError(err, t("ai.saveFailed")) });
    } finally {
      setSaving(false);
    }
  };

  const handleTest = async () => {
    setTesting(true);
    setFeedback(null);
    try {
      const res = await testAiConfig({
        base_url: baseUrl,
        model,
        api_key: apiKey.trim() || undefined,
        reasoning_effort: reasoningEffort,
      });
      await queryClient.invalidateQueries({ queryKey: AI_CONFIG_QUERY_KEY });
      setApiKey("");
      setFeedback({
        kind: "ok",
        text: t("ai.testPassed", { model: res.model, latency: res.latency_ms }),
      });
    } catch (err) {
      setFeedback({ kind: "error", text: extractAiError(err, t("ai.testFailed")) });
    } finally {
      setTesting(false);
    }
  };

  const handleClear = async () => {
    setClearing(true);
    setFeedback(null);
    try {
      const next = await clearAiConfig();
      queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
      setBaseUrl(next.base_url);
      setModel(next.model);
      setApiKey("");
      setReasoningEffort("");
      setConfirmClear(false);
      toast.success(t("ai.configCleared"));
    } catch (err) {
      setFeedback({ kind: "error", text: extractAiError(err) });
    } finally {
      setClearing(false);
    }
  };

  return (
    <section className="settings-section-enter ai-settings-section">
      <ConfirmDialog
        open={confirmClear}
        title={t("ai.clearConfirmTitle")}
        description={t("ai.clearConfirmDesc")}
        confirmLabel={t("ai.clearConfig")}
        danger
        busy={clearing}
        onConfirm={() => void handleClear()}
        onCancel={() => setConfirmClear(false)}
      />

      <div className="settings-title">
        <h2>{t("ai.settingsTitle")}</h2>
        <p>{t("ai.settingsSubtitle")}</p>
      </div>

      <div className="ai-preset-row" role="group" aria-label={t("ai.presetsLabel")}>
        {PRESETS.map((preset) => {
          const active = baseUrl.trim().replace(/\/+$/, "") === preset.baseUrl;
          return (
            <button
              key={preset.id}
              type="button"
              className={`ai-preset-chip ${active ? "active" : ""}`}
              onClick={() => applyPreset(preset)}
            >
              {preset.label}
            </button>
          );
        })}
      </div>

      {isLoading ? (
        <div className="ai-settings-loading">
          <Loader2 className="w-4 h-4 animate-spin" />
          <span>{t("action.loading")}</span>
        </div>
      ) : (
        <div className="ai-settings-form">
          <label className="ai-field">
            <span>{t("ai.baseUrl")}</span>
            <input
              type="url"
              className="field"
              value={baseUrl}
              onChange={(e) => setBaseUrl(e.target.value)}
              placeholder="https://api.deepseek.com/v1"
            />
          </label>

          <label className="ai-field">
            <span>{t("ai.modelName")}</span>
            <input
              type="text"
              className="field"
              value={model}
              onChange={(e) => setModel(e.target.value)}
              placeholder="deepseek-chat"
            />
          </label>

          <label className="ai-field">
            <span>{t("ai.apiKey")}</span>
            <input
              type="password"
              className="field"
              value={apiKey}
              onChange={(e) => setApiKey(e.target.value)}
              placeholder={config?.has_key ? t("ai.apiKeySavedHint", { mask: config.key_mask }) : t("ai.apiKeyPlaceholder")}
              autoComplete="off"
            />
            <small>{t("ai.apiKeyDesc")}</small>
          </label>

          <label className="ai-field">
            <span>{t("ai.reasoningEffort")}</span>
            <select
              className="field select"
              value={reasoningEffort}
              onChange={(e) => setReasoningEffort(e.target.value)}
            >
              <option value="">{t("ai.reasoningDefault")}</option>
              <option value="low">{t("ai.reasoningLow")}</option>
              <option value="medium">{t("ai.reasoningMedium")}</option>
              <option value="high">{t("ai.reasoningHigh")}</option>
            </select>
          </label>

          {feedback && (
            <div className={`ai-settings-feedback ${feedback.kind}`} role="status">
              {feedback.kind === "ok" && <Check className="w-4 h-4 flex-shrink-0" />}
              <span>{feedback.text}</span>
            </div>
          )}

          <div className="ai-settings-actions">
            <button
              type="button"
              className="btn primary"
              disabled={saving || testing}
              onClick={() => void handleTest()}
            >
              {testing ? <Loader2 className="w-4 h-4 animate-spin" /> : <Sparkles className="w-4 h-4" />}
              {testing ? t("ai.testing") : t("ai.saveAndTest")}
            </button>
            <button
              type="button"
              className="btn"
              disabled={saving || testing}
              onClick={() => void handleSave()}
            >
              {saving ? <Loader2 className="w-4 h-4 animate-spin" /> : null}
              {t("ai.saveOnly")}
            </button>
            {config?.has_key && (
              <button
                type="button"
                className="btn danger"
                disabled={saving || testing || clearing}
                onClick={() => setConfirmClear(true)}
              >
                <Trash2 className="w-4 h-4" />
                {t("ai.clearConfig")}
              </button>
            )}
          </div>
        </div>
      )}

      <div className="info-box">
        <p>{t("ai.settingsNote")}</p>
      </div>
    </section>
  );
}
