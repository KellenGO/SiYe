import { useEffect, useState } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { Check, Eye, EyeOff, KeyRound, Loader2, Pencil, Plus, Sparkles, Trash2, X } from "lucide-react";
import { toast } from "sonner";
import { useTranslation } from "react-i18next";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { AI_CONFIG_QUERY_KEY, useAiConfig } from "@/hooks/useAiMode";
import {
  activateAiProfile,
  clearAiConfig,
  createAiProfile,
  deleteAiProfile,
  extractAiError,
  testSavedAiProfile,
  updateAiProfile,
  type AiProfilePublic,
} from "@/lib/aiApi";

const PRESETS = [
  { id: "deepseek", label: "DeepSeek", baseUrl: "https://api.deepseek.com/v1", model: "deepseek-chat" },
  { id: "gemini", label: "Gemini", baseUrl: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash" },
  { id: "openai", label: "OpenAI", baseUrl: "https://api.openai.com/v1", model: "gpt-4o-mini" },
  { id: "custom", labelKey: "ai.presetCustom", baseUrl: "", model: "" },
] as const;

function displayHost(url: string): string {
  try {
    return new URL(url).hostname || url;
  } catch {
    return url;
  }
}

function sameOrigin(left: string, right: string): boolean {
  try {
    return new URL(left).origin === new URL(right).origin;
  } catch {
    return false;
  }
}

export function AiSettings() {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const { data: config, isLoading } = useAiConfig();

  const profiles = config?.profiles ?? [];

  const [formOpen, setFormOpen] = useState(false);
  const [editingId, setEditingId] = useState<string | null>(null);
  const [name, setName] = useState("DeepSeek");
  const [baseUrl, setBaseUrl] = useState("https://api.deepseek.com/v1");
  const [model, setModel] = useState("deepseek-chat");
  const [apiKey, setApiKey] = useState("");
  const [showKey, setShowKey] = useState(false);
  const [reasoningEffort, setReasoningEffort] = useState("");
  const [visionEnabled, setVisionEnabled] = useState(false);

  const [saving, setSaving] = useState(false);
  const [testing, setTesting] = useState(false);
  const [testingProfileId, setTestingProfileId] = useState<string | null>(null);
  const [activatingId, setActivatingId] = useState<string | null>(null);
  const [deletingTarget, setDeletingTarget] = useState<AiProfilePublic | null>(null);
  const [clearingAll, setClearingAll] = useState(false);
  const [deleting, setDeleting] = useState(false);
  const [feedback, setFeedback] = useState<{ kind: "ok" | "error"; text: string } | null>(null);

  useEffect(() => {
    if (!isLoading && profiles.length === 0 && editingId === null) {
      setFormOpen(true);
    }
  }, [isLoading, profiles.length, editingId]);

  const editingProfile = editingId ? profiles.find((p) => p.id === editingId) || null : null;
  const canKeepKey = Boolean(editingProfile?.has_key && sameOrigin(baseUrl, editingProfile.base_url));

  const startAddNew = () => {
    setEditingId(null);
    setName("DeepSeek");
    setBaseUrl("https://api.deepseek.com/v1");
    setModel("deepseek-chat");
    setApiKey("");
    setShowKey(false);
    setReasoningEffort("");
    setVisionEnabled(false);
    setFeedback(null);
    setFormOpen(true);
  };

  const startEditProfile = (profile: AiProfilePublic) => {
    setEditingId(profile.id);
    setName(profile.name);
    setBaseUrl(profile.base_url);
    setModel(profile.model);
    setApiKey("");
    setShowKey(false);
    setReasoningEffort(profile.reasoning_effort || "");
    setVisionEnabled(profile.vision_enabled === true);
    setFeedback(null);
    setFormOpen(true);
  };

  const cancelForm = () => {
    setEditingId(null);
    setApiKey("");
    setShowKey(false);
    setFeedback(null);
    if (profiles.length > 0) {
      setFormOpen(false);
    }
  };

  const applyPreset = (preset: (typeof PRESETS)[number]) => {
    setVisionEnabled(false);
    if (preset.id === "custom") {
      setName("");
      setBaseUrl("");
      setModel("");
    } else {
      if (!editingId || !name.trim() || PRESETS.some((p) => "label" in p && p.label === name.trim())) {
        setName(preset.label);
      }
      setBaseUrl(preset.baseUrl);
      setModel(preset.model);
    }
    setFeedback(null);
  };

  const persistForm = async () => {
    const payload = {
      name: name.trim(),
      base_url: baseUrl,
      model,
      api_key: apiKey.trim() || undefined,
      reasoning_effort: reasoningEffort,
      vision_enabled: visionEnabled,
    };
    if (editingId) {
      const next = await updateAiProfile(editingId, payload);
      queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
      return { next, targetId: editingId, updated: true };
    }
    const next = await createAiProfile(payload);
    queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
    return { next, targetId: next.active_id || next.profiles?.[next.profiles.length - 1]?.id || null, updated: false };
  };

  const handleSave = async () => {
    setSaving(true);
    setFeedback(null);
    try {
      const { updated } = await persistForm();
      setApiKey("");
      setShowKey(false);
      setEditingId(null);
      setFormOpen(false);
      const msg = updated ? t("ai.profileUpdated") : t("ai.profileSaved");
      setFeedback({ kind: "ok", text: msg });
      toast.success(msg);
    } catch (err) {
      setFeedback({ kind: "error", text: extractAiError(err, t("ai.saveFailed")) });
    } finally {
      setSaving(false);
    }
  };

  const handleSaveAndTest = async () => {
    setTesting(true);
    setFeedback(null);
    try {
      const { targetId, updated } = await persistForm();
      setApiKey("");
      setShowKey(false);
      if (targetId) {
        const res = await testSavedAiProfile(targetId);
        const passMsg = t("ai.testPassed", { model: res.model, latency: res.latency_ms });
        setFeedback({ kind: "ok", text: passMsg });
        toast.success(passMsg);
      } else {
        toast.success(updated ? t("ai.profileUpdated") : t("ai.profileSaved"));
      }
      setEditingId(null);
      setFormOpen(false);
    } catch (err) {
      setFeedback({ kind: "error", text: extractAiError(err, t("ai.testFailed")) });
    } finally {
      setTesting(false);
    }
  };

  const handleActivate = async (profileId: string) => {
    setActivatingId(profileId);
    setFeedback(null);
    try {
      const next = await activateAiProfile(profileId);
      queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
      toast.success(t("ai.activated"));
    } catch (err) {
      toast.error(extractAiError(err));
    } finally {
      setActivatingId(null);
    }
  };

  const handleTestSaved = async (profile: AiProfilePublic) => {
    setTestingProfileId(profile.id);
    setFeedback(null);
    try {
      const res = await testSavedAiProfile(profile.id);
      const msg = `${profile.name} · ${t("ai.testPassed", { model: res.model, latency: res.latency_ms })}`;
      setFeedback({ kind: "ok", text: msg });
      toast.success(msg);
    } catch (err) {
      const msg = `${profile.name} · ${extractAiError(err, t("ai.testFailed"))}`;
      setFeedback({ kind: "error", text: msg });
      toast.error(msg);
    } finally {
      setTestingProfileId(null);
    }
  };

  const handleConfirmDelete = async () => {
    if (!deletingTarget && !clearingAll) return;
    setDeleting(true);
    setFeedback(null);
    try {
      if (clearingAll) {
        const next = await clearAiConfig();
        queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
        setVisionEnabled(false);
        setEditingId(null);
        setFormOpen(true);
        toast.success(t("ai.configCleared"));
      } else if (deletingTarget) {
        const next = await deleteAiProfile(deletingTarget.id);
        queryClient.setQueryData(AI_CONFIG_QUERY_KEY, next);
        if (editingId === deletingTarget.id) {
          setEditingId(null);
          setApiKey("");
          setVisionEnabled(false);
        }
        if (!next.profiles?.length) {
          setVisionEnabled(false);
          setFormOpen(true);
        }
        toast.success(t("ai.configCleared"));
      }
      setDeletingTarget(null);
      setClearingAll(false);
    } catch (err) {
      toast.error(extractAiError(err));
    } finally {
      setDeleting(false);
    }
  };

  return (
    <section className="settings-section-enter ai-settings-section">
      <ConfirmDialog
        open={deletingTarget !== null || clearingAll}
        title={
          clearingAll
            ? t("ai.clearConfirmTitle")
            : t("ai.deleteProfileTitle", { name: deletingTarget?.name || "" })
        }
        description={clearingAll ? t("ai.clearConfirmDesc") : t("ai.deleteProfileDesc")}
        confirmLabel={clearingAll ? t("ai.clearConfig") : t("ai.deleteProfile")}
        danger
        busy={deleting}
        onConfirm={() => void handleConfirmDelete()}
        onCancel={() => {
          setDeletingTarget(null);
          setClearingAll(false);
        }}
      />

      <div className="settings-title">
        <h2>{t("ai.settingsTitle")}</h2>
        <p>{t("ai.settingsSubtitle")}</p>
      </div>

      {isLoading ? (
        <div className="ai-settings-loading">
          <Loader2 className="w-4 h-4 animate-spin" />
          <span>{t("action.loading")}</span>
        </div>
      ) : (
        <>
          {profiles.length > 0 && (
            <div className="ai-profiles-panel">
              <div className="ai-profiles-head">
                <span className="ai-profiles-heading">
                  <KeyRound className="w-4 h-4" />
                  {t("ai.savedProfilesTitle")}（{profiles.length}）
                </span>
                <div className="ai-profiles-head-actions">
                  <button type="button" className="btn small primary" onClick={startAddNew}>
                    <Plus className="w-3.5 h-3.5" />
                    {t("ai.addProfile")}
                  </button>
                  {profiles.length > 1 && (
                    <button type="button" className="btn small danger" onClick={() => setClearingAll(true)}>
                      <Trash2 className="w-3.5 h-3.5" />
                      {t("ai.clearConfig")}
                    </button>
                  )}
                </div>
              </div>

              <div className="ai-profiles-list">
                {profiles.map((profile) => {
                  const isTestingThis = testingProfileId === profile.id;
                  const isActivatingThis = activatingId === profile.id;
                  return (
                    <div
                      key={profile.id}
                      className={`ai-profile-card ${profile.is_active ? "is-active" : ""} ${editingId === profile.id ? "is-editing" : ""}`}
                    >
                      <div className="ai-profile-main">
                        <div className="ai-profile-title-row">
                          <strong className="ai-profile-name">{profile.name}</strong>
                          {profile.is_active && <span className="ai-profile-badge">{t("ai.activeBadge")}</span>}
                          <span className="ai-profile-model">{profile.model}</span>
                          {profile.vision_enabled && <span className="ai-profile-badge">{t("ai.vision")}</span>}
                        </div>
                        <div className="ai-profile-meta">
                          <span>{displayHost(profile.base_url)}</span>
                          <span aria-hidden="true">·</span>
                          <code className="ai-profile-key-mask">{profile.key_mask || "••••••••"}</code>
                          {profile.reasoning_effort && (
                            <>
                              <span aria-hidden="true">·</span>
                              <span>{t(`ai.reasoning${profile.reasoning_effort.charAt(0).toUpperCase()}${profile.reasoning_effort.slice(1)}`)}</span>
                            </>
                          )}
                        </div>
                      </div>
                      <div className="ai-profile-actions">
                        {!profile.is_active && (
                          <button
                            type="button"
                            className="btn small"
                            disabled={isActivatingThis}
                            onClick={() => void handleActivate(profile.id)}
                          >
                            {isActivatingThis ? <Loader2 className="w-3.5 h-3.5 animate-spin" /> : null}
                            {t("ai.setActive")}
                          </button>
                        )}
                        <button
                          type="button"
                          className="btn small"
                          disabled={isTestingThis}
                          onClick={() => void handleTestSaved(profile)}
                        >
                          {isTestingThis ? <Loader2 className="w-3.5 h-3.5 animate-spin" /> : <Sparkles className="w-3.5 h-3.5" />}
                          {isTestingThis ? t("ai.testing") : t("ai.testProfile")}
                        </button>
                        <button
                          type="button"
                          className="btn small"
                          onClick={() => startEditProfile(profile)}
                        >
                          <Pencil className="w-3.5 h-3.5" />
                          {t("ai.editProfile")}
                        </button>
                        <button
                          type="button"
                          className="btn small danger"
                          aria-label={`${t("ai.deleteProfile")} ${profile.name}`}
                          onClick={() => setDeletingTarget(profile)}
                        >
                          <Trash2 className="w-3.5 h-3.5" />
                        </button>
                      </div>
                    </div>
                  );
                })}
              </div>
            </div>
          )}

          {feedback && (
            <div className={`ai-settings-feedback ${feedback.kind}`} role="status">
              {feedback.kind === "ok" && <Check className="w-4 h-4 flex-shrink-0" />}
              <span>{feedback.text}</span>
            </div>
          )}

          {formOpen && (
            <div className="ai-editor-card">
              <div className="ai-editor-head">
                <h3>
                  {editingProfile
                    ? t("ai.editingProfileTitle", { name: editingProfile.name })
                    : t("ai.addProfileTitle")}
                </h3>
                {profiles.length > 0 && (
                  <button type="button" className="btn small" onClick={cancelForm}>
                    <X className="w-3.5 h-3.5" />
                    {t("ai.cancelEdit")}
                  </button>
                )}
              </div>

              <div className="ai-preset-row" role="group" aria-label={t("ai.presetsLabel")}>
                {PRESETS.map((preset) => {
                  const label = "labelKey" in preset ? t(preset.labelKey) : preset.label;
                  const active =
                    preset.id === "custom"
                      ? !PRESETS.some((p) => p.id !== "custom" && baseUrl.trim().replace(/\/+$/, "") === p.baseUrl)
                      : baseUrl.trim().replace(/\/+$/, "") === preset.baseUrl;
                  return (
                    <button
                      key={preset.id}
                      type="button"
                      className={`ai-preset-chip ${active ? "active" : ""}`}
                      onClick={() => applyPreset(preset)}
                    >
                      {label}
                    </button>
                  );
                })}
              </div>

              <div className="ai-settings-form">
                <label className="ai-field">
                  <span>{t("ai.profileName")}</span>
                  <input
                    type="text"
                    className="field"
                    value={name}
                    maxLength={60}
                    onChange={(e) => setName(e.target.value)}
                    placeholder={t("ai.profileNamePlaceholder")}
                  />
                </label>

                <label className="ai-field">
                  <span>{t("ai.baseUrl")}</span>
                  <input
                    type="url"
                    className="field"
                    value={baseUrl}
                    onChange={(e) => { setBaseUrl(e.target.value); setVisionEnabled(false); }}
                    placeholder="https://api.deepseek.com/v1"
                  />
                </label>

                <label className="ai-field">
                  <span>{t("ai.modelName")}</span>
                  <input
                    type="text"
                    className="field"
                    value={model}
                    onChange={(e) => { setModel(e.target.value); setVisionEnabled(false); }}
                    placeholder="deepseek-chat"
                  />
                </label>

                <div className="ai-field">
                  <span>{t("ai.apiKey")}</span>
                  <div className="ai-key-input-wrap">
                    <input
                      type={showKey ? "text" : "password"}
                      className="field ai-key-input"
                      value={apiKey}
                      onChange={(e) => setApiKey(e.target.value)}
                      placeholder={
                        canKeepKey && editingProfile
                          ? t("ai.apiKeySavedHint", { mask: editingProfile.key_mask })
                          : t("ai.apiKeyPlaceholder")
                      }
                      autoComplete="off"
                    />
                    <button
                      type="button"
                      className="ai-key-eye-btn"
                      onClick={() => setShowKey((v) => !v)}
                      aria-label={showKey ? t("ai.hideKey") : t("ai.showKey")}
                      title={showKey ? t("ai.hideKey") : t("ai.showKey")}
                    >
                      {showKey ? <EyeOff className="w-4 h-4" /> : <Eye className="w-4 h-4" />}
                    </button>
                  </div>
                  <small>{t("ai.apiKeyDesc")}</small>
                </div>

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

                <label className="ai-field">
                  <span className="flex items-center gap-2">
                    <input
                      type="checkbox"
                      checked={visionEnabled}
                      onChange={(e) => setVisionEnabled(e.target.checked)}
                    />
                    {t("ai.vision")}
                  </span>
                  <small>{t("ai.visionHint")}</small>
                </label>

                <div className="ai-settings-actions">
                  <button
                    type="button"
                    className="btn primary"
                    disabled={saving || testing || (!canKeepKey && !apiKey.trim())}
                    onClick={() => void handleSaveAndTest()}
                  >
                    {testing ? <Loader2 className="w-4 h-4 animate-spin" /> : <Sparkles className="w-4 h-4" />}
                    {testing ? t("ai.testing") : t("ai.saveAndTest")}
                  </button>
                  <button
                    type="button"
                    className="btn"
                    disabled={saving || testing || (!canKeepKey && !apiKey.trim())}
                    onClick={() => void handleSave()}
                  >
                    {saving ? <Loader2 className="w-4 h-4 animate-spin" /> : null}
                    {t("ai.saveOnly")}
                  </button>
                </div>
              </div>
            </div>
          )}
        </>
      )}

      <div className="info-box">
        <p>{t("ai.settingsNote")}</p>
      </div>
    </section>
  );
}
