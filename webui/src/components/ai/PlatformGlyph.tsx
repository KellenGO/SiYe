import type { PlatformSlug } from "@/types/search";

interface PlatformGlyphProps {
  platform: PlatformSlug;
  size?: number;
  className?: string;
}

/**
 * 极简线面统一的四平台图标（用于 AI 模式平台切换与来源标签）。
 * 使用 currentColor 继承语义色，确保在深浅模式与 8 种主题色下都克制清晰。
 */
export function PlatformGlyph({ platform, size = 14, className }: PlatformGlyphProps) {
  switch (platform) {
    case "xhs":
      return (
        <svg
          width={size}
          height={size}
          viewBox="0 0 16 16"
          fill="none"
          aria-hidden="true"
          className={className}
        >
          <rect
            x="2"
            y="2.5"
            width="12"
            height="11"
            rx="3"
            stroke="currentColor"
            strokeWidth="1.45"
          />
          <path
            d="M5.2 6.2h5.6M5.2 9.4h3.6"
            stroke="currentColor"
            strokeWidth="1.45"
            strokeLinecap="round"
          />
        </svg>
      );
    case "douyin":
      return (
        <svg
          width={size}
          height={size}
          viewBox="0 0 16 16"
          fill="none"
          aria-hidden="true"
          className={className}
        >
          <path
            d="M9.6 2.3v7.5a2.65 2.65 0 1 1-1.9-2.54"
            stroke="currentColor"
            strokeWidth="1.5"
            strokeLinecap="round"
            strokeLinejoin="round"
          />
          <path
            d="M9.6 3.1c.68 1.25 1.85 2.15 3.35 2.3"
            stroke="currentColor"
            strokeWidth="1.5"
            strokeLinecap="round"
          />
        </svg>
      );
    case "bilibili":
      return (
        <svg
          width={size}
          height={size}
          viewBox="0 0 16 16"
          fill="none"
          aria-hidden="true"
          className={className}
        >
          <path
            d="M5.3 2.4 7 4.4M10.7 2.4 9 4.4"
            stroke="currentColor"
            strokeWidth="1.4"
            strokeLinecap="round"
          />
          <rect
            x="2"
            y="4.5"
            width="12"
            height="8.8"
            rx="2.6"
            stroke="currentColor"
            strokeWidth="1.45"
          />
          <path
            d="M5.9 8.2v1.6M10.1 8.2v1.6"
            stroke="currentColor"
            strokeWidth="1.55"
            strokeLinecap="round"
          />
        </svg>
      );
    case "zhihu":
      return (
        <svg
          width={size}
          height={size}
          viewBox="0 0 16 16"
          fill="none"
          aria-hidden="true"
          className={className}
        >
          <path
            d="M3.2 4.6h4.5M5.45 4.6v6.8M3.1 8.1h4.6"
            stroke="currentColor"
            strokeWidth="1.45"
            strokeLinecap="round"
          />
          <rect
            x="9.3"
            y="4.6"
            width="3.9"
            height="6.8"
            rx="1.2"
            stroke="currentColor"
            strokeWidth="1.45"
          />
        </svg>
      );
  }
}
