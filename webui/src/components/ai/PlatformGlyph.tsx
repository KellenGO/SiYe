import type { PlatformSlug } from "@/types/search";

interface PlatformGlyphProps {
  platform: PlatformSlug;
  size?: number;
  variant?: "mono" | "brand";
  className?: string;
}

/**
 * 四平台自定义 SVG 图标：
 * - `brand`：带各平台辨识度色彩，用于输入框悬浮平台方块；
 * - `mono`：继承 currentColor 的克制单色线稿，用于消息标签与来源折叠栏。
 */
export function PlatformGlyph({
  platform,
  size = 14,
  variant = "mono",
  className,
}: PlatformGlyphProps) {
  if (variant === "brand") {
    switch (platform) {
      case "xhs":
        return (
          <svg
            width={size}
            height={size}
            viewBox="0 0 18 18"
            fill="none"
            aria-hidden="true"
            className={className}
          >
            <rect x="1.5" y="1.5" width="15" height="15" rx="4.2" fill="#FF2442" />
            <path
              d="M5.1 6.5h7.8M5.1 9.5h5.8M5.1 12.2h3.4"
              stroke="#FFFFFF"
              strokeWidth="1.55"
              strokeLinecap="round"
            />
            <circle cx="12.2" cy="12.1" r="1.05" fill="#FFFFFF" />
          </svg>
        );
      case "douyin":
        return (
          <svg
            width={size}
            height={size}
            viewBox="0 0 18 18"
            fill="none"
            aria-hidden="true"
            className={className}
          >
            <rect x="1.5" y="1.5" width="15" height="15" rx="4.2" fill="#161823" />
            <path
              d="M10.2 4.3v6.55a2.3 2.3 0 1 1-1.7-2.22"
              stroke="#25F4EE"
              strokeWidth="1.65"
              strokeLinecap="round"
              strokeLinejoin="round"
              transform="translate(-0.55 -0.35)"
            />
            <path
              d="M10.2 4.8c.65 1.15 1.65 1.9 2.9 2.05"
              stroke="#FE2C55"
              strokeWidth="1.65"
              strokeLinecap="round"
              transform="translate(0.5 0.35)"
            />
            <path
              d="M10.2 4.3v6.55a2.3 2.3 0 1 1-1.7-2.22M10.2 4.8c.65 1.15 1.65 1.9 2.9 2.05"
              stroke="#FFFFFF"
              strokeWidth="1.55"
              strokeLinecap="round"
              strokeLinejoin="round"
            />
          </svg>
        );
      case "bilibili":
        return (
          <svg
            width={size}
            height={size}
            viewBox="0 0 18 18"
            fill="none"
            aria-hidden="true"
            className={className}
          >
            <path
              d="M6.1 2.7 7.9 4.8M11.9 2.7 10.1 4.8"
              stroke="#00A1D6"
              strokeWidth="1.6"
              strokeLinecap="round"
            />
            <rect x="1.8" y="4.7" width="14.4" height="10.4" rx="3.2" fill="#00A1D6" />
            <path
              d="M6.4 8.7v2.2M11.6 8.7v2.2"
              stroke="#FFFFFF"
              strokeWidth="1.75"
              strokeLinecap="round"
            />
          </svg>
        );
      case "zhihu":
        return (
          <svg
            width={size}
            height={size}
            viewBox="0 0 18 18"
            fill="none"
            aria-hidden="true"
            className={className}
          >
            <rect x="1.5" y="1.5" width="15" height="15" rx="4.2" fill="#0066FF" />
            <path
              d="M4.6 5.9h4.1M6.65 5.9v6.2M4.5 9.1h4.2"
              stroke="#FFFFFF"
              strokeWidth="1.45"
              strokeLinecap="round"
            />
            <rect
              x="10"
              y="5.9"
              width="3.5"
              height="6.2"
              rx="1"
              stroke="#FFFFFF"
              strokeWidth="1.45"
            />
          </svg>
        );
    }
  }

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
