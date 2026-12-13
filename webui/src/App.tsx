import { Suspense, lazy, useCallback, useEffect, useRef, useState } from 'react'
import { Toaster } from 'sonner'
import { Header, type SettingsSection, type ViewMode } from '@/components/layout/Header'
import { AuthorFooter } from '@/components/layout/AuthorFooter'
import { ScrollToTopButton } from '@/components/layout/ScrollToTopButton'
import { LicenseDisclaimer, isLicenseAccepted } from '@/components/license/LicenseDisclaimer'
import { SearchPage } from '@/components/search/SearchPage'
import type { LocalSearchFilters } from '@/components/localSearch/LocalSearchPage'
import { AccountAutoSync } from '@/components/accounts/AccountAutoSync'
import { GettingStarted } from '@/components/help/GettingStarted'
import { useOnboarding } from '@/hooks/useOnboarding'
import { useTranslation } from 'react-i18next'
import type { PlatformSlug } from '@/types/search'
import type { PendingAiPrompt } from '@/components/ai/AiModePage'
import { SelectionContext } from '@/components/ai/SelectionContext'
import type { AiSelectionDraft } from '@/lib/aiSelection'

// 非搜索页按需加载，搜索主页面保持同步加载。
const AccountsPage = lazy(() =>
  import('@/components/accounts/AccountsPage').then((m) => ({ default: m.AccountsPage }))
)
const FavoritesPage = lazy(() =>
  import('@/components/favorites/FavoritesPage').then((m) => ({ default: m.FavoritesPage }))
)
const HistoryPage = lazy(() =>
  import('@/components/history/HistoryPage').then((m) => ({ default: m.HistoryPage }))
)
const AiModePage = lazy(() =>
  import('@/components/ai/AiModePage').then((m) => ({ default: m.AiModePage }))
)
const HelpPage = lazy(() =>
  import('@/components/help/HelpPage').then((m) => ({ default: m.HelpPage }))
)
const LocalSearchPage = lazy(() =>
  import('@/components/localSearch/LocalSearchPage').then((m) => ({ default: m.LocalSearchPage }))
)

/** 浅蓝色 Suspense 占位（不闪屏）。 */
function PageLoading() {
  return (
    <div className="pt-16 flex justify-center">
      <div className="inline-block animate-dsh-spin rounded-full h-8 w-8 border-2 border-sky-300 border-t-transparent" />
    </div>
  )
}

type FavoritesSection = 'local' | 'remote'

function routeFromHash(): { view: ViewMode; settings: SettingsSection; favorites: FavoritesSection; home: boolean; aiConvId: string | null } {
  const path = window.location.hash.replace(/^#/, '') || '/'
  if (path === '/ai' || path.startsWith('/ai/')) {
    const convId = path.startsWith('/ai/') ? path.slice(4).split('/')[0] || null : null
    return { view: 'ai', settings: 'search', favorites: 'local', home: false, aiConvId: convId }
  }
  if (path.startsWith('/favorites/remote')) return { view: 'favorites', settings: 'search', favorites: 'remote', home: false, aiConvId: null }
  if (path.startsWith('/favorites')) return { view: 'favorites', settings: 'search', favorites: 'local', home: false, aiConvId: null }
  if (path.startsWith('/settings/accounts')) return { view: 'accounts', settings: 'accounts', favorites: 'local', home: false, aiConvId: null }
  if (path.startsWith('/settings/ai')) return { view: 'accounts', settings: 'ai', favorites: 'local', home: false, aiConvId: null }
  if (path.startsWith('/settings/appearance')) return { view: 'accounts', settings: 'appearance', favorites: 'local', home: false, aiConvId: null }
  if (path.startsWith('/settings')) return { view: 'accounts', settings: 'search', favorites: 'local', home: false, aiConvId: null }
  if (path.startsWith('/local-search')) return { view: 'local-search', settings: 'search', favorites: 'local', home: false, aiConvId: null }
  if (path.startsWith('/history')) return { view: 'history', settings: 'search', favorites: 'local', home: false, aiConvId: null }
  if (path.startsWith('/help')) return { view: 'help', settings: 'search', favorites: 'local', home: false, aiConvId: null }
  if (path.startsWith('/search')) return { view: 'search', settings: 'search', favorites: 'local', home: false, aiConvId: null }
  return { view: 'search', settings: 'search', favorites: 'local', home: true, aiConvId: null }
}

function AppContent() {
  const { t } = useTranslation()
  const onboarding = useOnboarding()
  const initialRoute = routeFromHash()
  // Initialize by checking localStorage if license has been accepted
  const [licenseAccepted, setLicenseAccepted] = useState(() => isLicenseAccepted())
  // State for showing disclaimer manually
  const [showDisclaimer, setShowDisclaimer] = useState(false)
  // View mode toggle
  const [viewMode, setViewMode] = useState<ViewMode>(initialRoute.view)
  const previousView = useRef(initialRoute.view)
  const [animatedView, setAnimatedView] = useState<ViewMode | null>(null)
  const [settingsSection, setSettingsSection] = useState<SettingsSection>(initialRoute.settings)
  const [accountsVisited, setAccountsVisited] = useState(initialRoute.view === 'accounts')
  const [searchVisited, setSearchVisited] = useState(initialRoute.view === 'search')
  const [localFilters, setLocalFilters] = useState<LocalSearchFilters>()
  const [compactNotifications, setCompactNotifications] = useState(
    () => window.matchMedia('(max-width: 700px)').matches,
  )
  useEffect(() => {
    const media = window.matchMedia('(max-width: 700px)')
    const sync = () => setCompactNotifications(media.matches)
    media.addEventListener('change', sync)
    return () => media.removeEventListener('change', sync)
  }, [])
  useEffect(() => {
    if (viewMode === 'accounts') setAccountsVisited(true)
    if (viewMode === 'search') setSearchVisited(true)
  }, [viewMode])
  const [favoritesSection, setFavoritesSection] = useState<FavoritesSection>(initialRoute.favorites)
  const [aiConvId, setAiConvId] = useState<string | null>(initialRoute.aiConvId)
  const [aiTurnTarget, setAiTurnTarget] = useState<{ conversation: string; turn: string } | null>(null)
  const [pendingAiPrompt, setPendingAiPrompt] = useState<PendingAiPrompt | null>(null)
  const [selectionDraft, setSelectionDraft] = useState<AiSelectionDraft | null>(null)
  const aiDrafts = useRef(new Map<string | null, string>())
  const pendingAiSeq = useRef(0)
  const [homeRoute, setHomeRoute] = useState(initialRoute.view !== 'search' || initialRoute.home)

  useEffect(() => {
    const syncRoute = () => {
      const route = routeFromHash()
      if (route.view !== previousView.current) {
        setAnimatedView(route.view)
        previousView.current = route.view
      }
      setViewMode(route.view)
      setSettingsSection(route.settings)
      setFavoritesSection(route.favorites)
      setAiConvId(route.aiConvId)
      if (route.view === 'search') setHomeRoute(route.home)
    }
    window.addEventListener('hashchange', syncRoute)
    return () => window.removeEventListener('hashchange', syncRoute)
  }, [])

  const navigate = (mode: ViewMode, section?: SettingsSection) => {
    // 已经在搜索板块里再点「搜索」= 回首页。结果页的 hash 也是 /search，
    // 只比较 hash 会走进"已在该路由"分支，homeRoute 永远翻不过来。
    const nextHash = mode === 'accounts'
      ? `/settings/${section || settingsSection}`
      : mode === 'ai'
        ? '/ai'
      : mode === 'favorites'
        ? '/favorites/local'
        : mode === 'history'
          ? '/history'
          : mode === 'local-search'
            ? '/local-search'
            : mode === 'help'
            ? '/help'
            : mode === 'search' && viewMode === 'search'
              ? '/'
              : homeRoute ? '/' : '/search'
    if (window.location.hash === `#${nextHash}`) {
      const route = routeFromHash()
      setViewMode(route.view)
      setSettingsSection(route.settings)
      setFavoritesSection(route.favorites)
      setAiConvId(route.aiConvId)
      if (route.view === 'search') setHomeRoute(route.home)
    } else {
      window.location.hash = nextHash
    }
  }

  const openAiMode = useCallback(() => {
    window.location.hash = '/ai'
  }, [])

  const searchLocally = useCallback((query: string) => {
    setLocalFilters({ query, exclude: '', scope: 'all', platform: null })
    window.location.hash = '/local-search'
  }, [])

  const askAiFromHome = useCallback((question: string, platforms: PlatformSlug[]) => {
    const id = ++pendingAiSeq.current
    setSelectionDraft(null)
    setPendingAiPrompt({ id, question, platforms })
    window.location.hash = '/ai'
  }, [])

  const askSelection = useCallback((draft: AiSelectionDraft) => {
    setPendingAiPrompt(null)
    setSelectionDraft(draft)
    window.location.hash = '/ai'
  }, [])

  const selectAiConversation = useCallback((convId: string | null) => {
    const targetHash = convId ? `#/ai/${convId}` : '#/ai'
    if (window.location.hash !== targetHash) {
      window.location.hash = convId ? `/ai/${convId}` : '/ai'
    } else {
      setAiConvId(convId)
    }
  }, [])

  const openAiConversationAtTurn = useCallback((convId: string, turnId?: string) => {
    setAiTurnTarget(turnId ? { conversation: convId, turn: turnId } : null)
    selectAiConversation(convId)
  }, [selectAiConversation])

  const showSearchResultsRoute = useCallback((recovered = false) => {
    setHomeRoute(false)
    if (window.location.hash === '#/search') return
    if (recovered) window.history.replaceState(window.history.state, '', '#/search')
    else window.location.hash = '/search'
  }, [])

  const changeFavoritesSection = (section: FavoritesSection) => {
    setFavoritesSection(section)
    if (window.location.hash !== `#/favorites/${section}`) window.location.hash = `/favorites/${section}`
  }

  const handleLicenseAccept = () => {
    setLicenseAccepted(true)
    setShowDisclaimer(false)
  }

  const handleShowDisclaimer = () => {
    setShowDisclaimer(true)
  }

  return (
    <div className={`app-shell min-h-screen flex flex-col relative ${viewMode === 'search' && homeRoute ? 'home-route' : ''} ${viewMode === 'ai' ? 'ai-route' : ''} ${onboarding.step !== null ? 'has-onboarding' : ''}`}>
      {/* License Disclaimer Modal - Shows first or when triggered */}
      {(!licenseAccepted || showDisclaimer) && (
        <LicenseDisclaimer onAccept={handleLicenseAccept} />
      )}

      {/* 顶部栏：品牌 / 导航 / 本地服务 / 账号状态 / 主题 / 语言 / 帮助 */}
      {licenseAccepted && !showDisclaimer && (
        <Header viewMode={viewMode} settingsSection={settingsSection} onNavigate={navigate} />
      )}

      {/* 打开程序即自动检测并同步登录状态（结果走 toast，进行中给出细提示） */}
      {licenseAccepted && !showDisclaimer && <AccountAutoSync />}

      {/* Main Area */}
      <main className="flex-1 w-full">
        {licenseAccepted && !showDisclaimer && (
          <SelectionContext.Provider value={askSelection}>
          <div className="app-main-inner">
            <GettingStarted step={onboarding.step} onGoTo={onboarding.goTo} onDismiss={onboarding.dismiss} />
            {!onboarding.preferenceSaved && <p role="status" className="guide-storage-warning">{t("onboarding.storageUnavailable")}</p>}
            {/* 引导高亮按实际坐标定位，期间不对搜索容器做位移。 */}
            {(searchVisited || viewMode === 'search') && <div hidden={viewMode !== 'search'} className={onboarding.step === null && animatedView === 'search' && viewMode === 'search' ? 'app-page-enter' : undefined}>
              <SearchPage active={viewMode === 'search'} homeRequested={homeRoute} onSearchStarted={showSearchResultsRoute} onNavigateAccounts={() => navigate('accounts', 'accounts')} onAskAi={askAiFromHome} onOpenAiMode={openAiMode} onSearchLocal={searchLocally} />
            </div>}
            <Suspense fallback={<PageLoading />}>
              {viewMode !== 'accounts' && viewMode !== 'search' && <div key={viewMode} className={[animatedView === viewMode ? 'app-page-enter' : '', viewMode === 'ai' ? 'ai-route-frame' : ''].filter(Boolean).join(' ') || undefined}>
                {viewMode === 'ai' ? (
                  <AiModePage
                    conversationId={aiConvId}
                    initialTurnTarget={aiTurnTarget}
                    onConsumeTurnTarget={() => setAiTurnTarget(null)}
                    drafts={aiDrafts.current}
                    selectionDraft={selectionDraft}
                    onSelectionDraft={setSelectionDraft}
                    pendingPrompt={pendingAiPrompt}
                    onConsumePendingPrompt={() => setPendingAiPrompt(null)}
                    onSelectConversation={selectAiConversation}
                    onBackHome={() => { window.location.hash = '/' }}
                    onOpenAiSettings={() => navigate('accounts', 'ai')}
                  />
                ) : viewMode === 'favorites' ? (
                  <FavoritesPage activeTab={favoritesSection} onTabChange={changeFavoritesSection} onNavigateAccounts={() => navigate('accounts', 'accounts')} />
                ) : viewMode === 'help' ? (
                  <HelpPage onShowDisclaimer={handleShowDisclaimer} onStartGuide={() => onboarding.goTo(0)} />
                ) : viewMode === 'history' ? (
                  <HistoryPage />
                ) : viewMode === 'local-search' ? (
                  <LocalSearchPage
                    initialFilters={localFilters}
                    onRememberFilters={setLocalFilters}
                    onOpenAiConversation={openAiConversationAtTurn}
                    onNavigateFavorites={(tab) => {
                      const next = tab ?? 'local'
                      setFavoritesSection(next)
                      window.location.hash = `/favorites/${next}`
                    }}
                    onNavigateHistory={() => navigate('history')}
                  />
                ) : null}
              </div>}
            </Suspense>
            {/* Keep active login polling alive when navigating back to search. */}
            {(accountsVisited || viewMode === 'accounts') && <div hidden={viewMode !== 'accounts'} className={animatedView === 'accounts' && viewMode === 'accounts' ? 'app-page-enter' : undefined}>
              <Suspense fallback={<PageLoading />}>
                <AccountsPage
                  activeSection={settingsSection}
                  onSectionChange={(section) => navigate('accounts', section)}
                  onNavigateHelp={() => navigate('help')}
                />
              </Suspense>
            </div>}
          </div>
          </SelectionContext.Provider>
        )}
      </main>

      {/* 低调页脚：随页面内容滚动，AI 对话工作区全高显示不挂页脚 */}
      {licenseAccepted && !showDisclaimer && viewMode !== 'ai' && (
        <AuthorFooter onShowDisclaimer={handleShowDisclaimer} onNavigateHelp={() => navigate('help')} />
      )}

      {/* 列表长了要一键回顶：固定在右侧空白处，滚过一屏才出现 */}
      {licenseAccepted && !showDisclaimer && viewMode !== 'ai' && (
        <ScrollToTopButton longList={viewMode === 'history' || (viewMode === 'search' && !homeRoute)} />
      )}

      {/* 窄屏的顶部空间留给导航和页面操作；普通通知移到底部，避免挡住按钮。 */}
      <Toaster
        position={compactNotifications ? "bottom-center" : "top-right"}
        toastOptions={{
          className: 'glass-panel text-cyber-text-primary',
          style: {
            borderRadius: '12px',
          },
        }}
      />
    </div>
  )
}

export default function App() {
  return <AppContent />
}
