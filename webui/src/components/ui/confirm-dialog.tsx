import { useEffect, useId, useRef } from "react";
import { useTranslation } from "react-i18next";

/**
 * 屏幕正中的确认框。
 *
 * 项目里原来所有删除确认都用 `window.confirm`（浏览器原生弹窗，位置由浏览器
 * 决定、样式跟界面不一致），破坏性操作统一改到这里，确认按钮可标红。
 */
export function ConfirmDialog({
  open, title, description, hint, confirmLabel, danger = false, busy = false,
  rememberLabel, rememberChecked = false, onRememberChange, onConfirm, onCancel,
}: {
  open: boolean;
  title: string;
  description?: string;
  /** 补充说明，用更小的字号显示在正文下面。 */
  hint?: string;
  confirmLabel?: string;
  danger?: boolean;
  busy?: boolean;
  /** 传了就显示"下次不再提示"复选框，勾选状态由调用方持有。 */
  rememberLabel?: string;
  rememberChecked?: boolean;
  onRememberChange?: (checked: boolean) => void;
  onConfirm: () => void;
  onCancel: () => void;
}) {
  const { t } = useTranslation();
  const id = useId();
  const cancel = useRef<HTMLButtonElement>(null);
  // 调用方普遍传内联箭头函数，onCancel 每次父渲染都是新引用。
  // 放进依赖会让 effect 反复重跑、把焦点抢回「取消」，键盘用户 Tab 不走。
  const onCancelRef = useRef(onCancel);
  useEffect(() => { onCancelRef.current = onCancel; }, [onCancel]);
  useEffect(() => {
    if (!open) return;
    // 焦点默认给「取消」：破坏性操作不该让回车直接生效
    cancel.current?.focus();
    const escape = (event: KeyboardEvent) => {
      if (event.key === "Escape" && !event.isComposing && !event.defaultPrevented) onCancelRef.current();
    };
    document.addEventListener("keydown", escape);
    return () => document.removeEventListener("keydown", escape);
  }, [open]);
  if (!open) return null;
  return (
    <div className="confirm-overlay" onPointerDown={(event) => { if (event.target === event.currentTarget) onCancel(); }}>
      <div className="confirm-card" role="dialog" aria-modal="true" aria-labelledby={id}
        aria-describedby={description ? `${id}-description` : undefined}
        onKeyDown={(event) => {
          if (event.key !== "Tab") return;
          event.stopPropagation();
          const controls = event.currentTarget.querySelectorAll<HTMLElement>("input:enabled, button:enabled");
          const first = controls[0];
          const last = controls[controls.length - 1];
          if (event.target === (event.shiftKey ? first : last)) {
            event.preventDefault();
            (event.shiftKey ? last : first).focus();
          }
        }}>
        <h2 id={id} className="confirm-title">{title}</h2>
        {description && <p id={`${id}-description`} className="confirm-text">{description}</p>}
        {hint && <p className="confirm-hint">{hint}</p>}
        {rememberLabel && <label className="confirm-remember">
          <input type="checkbox" checked={rememberChecked} onChange={(event) => onRememberChange?.(event.target.checked)} />
          <span>{rememberLabel}</span>
        </label>}
        <div className="confirm-actions">
          <button type="button" className="btn" ref={cancel} onClick={onCancel}>{t("action.cancel")}</button>
          <button type="button" className={danger ? "btn danger-solid" : "btn primary"} disabled={busy} onClick={onConfirm}>{confirmLabel ?? t("action.confirm")}</button>
        </div>
      </div>
    </div>
  );
}
