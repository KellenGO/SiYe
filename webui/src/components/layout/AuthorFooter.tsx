import { useTranslation } from 'react-i18next'
import { Github, ShieldCheck } from 'lucide-react'

interface AuthorFooterProps {
  onShowDisclaimer?: () => void
  onNavigateHelp?: () => void
}

/** 原项目 GitHub（NanmiCoder/MediaCrawler）。 */
const ORIGINAL_PROJECT_URL = 'https://github.com/NanmiCoder/MediaCrawler'
/** 当前项目 GitHub（KellenGong 维护/改造的分支）。 */
const CURRENT_PROJECT_URL = 'https://github.com/KellenGO/SiYe'

/**
 * 页脚只保留署名与必要入口：原项目（MediaCrawler / 程序员阿江-Relakkes）
 * 与当前项目（KellenGong 维护）各自链到对应仓库，不堆叠说明文字。
 */
export function AuthorFooter({ onShowDisclaimer, onNavigateHelp }: AuthorFooterProps) {
  const { t } = useTranslation()

  return (
    <footer className="app-footer">
      <div className="app-footer-inner">
        <span className="app-footer-credit">
          {t('footer.attributionPrefix')}
          <a href={CURRENT_PROJECT_URL} target="_blank" rel="noopener noreferrer">KellenGong</a>
        </span>
        <div className="app-footer-links">
          <button type="button" onClick={onNavigateHelp}>{t('footer.help')}</button>
          <button type="button" onClick={onShowDisclaimer}>
            <ShieldCheck aria-hidden="true" />
            {t('footer.disclaimer')}
          </button>
          <a
            href={ORIGINAL_PROJECT_URL}
            target="_blank"
            rel="noopener noreferrer"
            aria-label={t('footer.originalProject')}
            title={t('footer.originalProject')}
          >
            <Github aria-hidden="true" />
          </a>
        </div>
      </div>
    </footer>
  )
}
