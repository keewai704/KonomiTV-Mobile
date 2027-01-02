/**
 * web-bml が使う localStorage / sessionStorage の代替。
 *
 * WKWebView のカスタムスキーム (konomitv-bml://) では localStorage が使えない
 * ことがあるため、ページの先頭でメモリ上の実装に差し替える。NVRAM の書き込みは
 * ネイティブに伝えて端末に保存してもらい、次にページを開くときに注入された値から
 * 戻す。受信機情報 (郵便番号・都道府県) は設定の値を毎回シードし直す。
 */

/** web-bml に渡す storagePrefix */
export const STORAGE_PREFIX = 'KonomiTV-BMLBrowser_'
/** web-bml に渡す nvramPrefix */
export const NVRAM_PREFIX = 'nvram_'
/** web-bml の NVRAM の localStorage キーの前置き (Web 版と同じ) */
export const RECEIVER_INFO_KEY_PREFIX = `${STORAGE_PREFIX}${NVRAM_PREFIX}prefix=receiverinfo%2F`

type StorageLike = {
  readonly length: number
  getItem(key: string): string | null
  setItem(key: string, value: string): void
  removeItem(key: string): void
  clear(): void
  key(index: number): string | null
}

type ChangeListener = (key: string, value: string | null) => void

function createStorage(onChange: ChangeListener = () => {}): StorageLike & { entries(): Map<string, string> } {
  const entries = new Map<string, string>()
  return {
    entries: () => entries,
    get length() {
      return entries.size
    },
    getItem(key: string): string | null {
      return entries.has(key) ? (entries.get(key) as string) : null
    },
    setItem(key: string, value: string): void {
      entries.set(String(key), String(value))
      onChange(String(key), String(value))
    },
    removeItem(key: string): void {
      entries.delete(key)
      onChange(key, null)
    },
    clear(): void {
      entries.clear()
    },
    key(index: number): string | null {
      const keys = [...entries.keys()]
      return index >= 0 && index < keys.length ? keys[index] : null
    },
  }
}

let persist: ChangeListener = () => {}
const memoryLocalStorage = createStorage((key, value) => {
  // 受信機情報はネイティブの設定が持つので、保存データには含めない
  if (key.startsWith(`${STORAGE_PREFIX}${NVRAM_PREFIX}`) && !key.startsWith(RECEIVER_INFO_KEY_PREFIX)) {
    persist(key, value)
  }
})
const memorySessionStorage = createStorage()

/** localStorage / sessionStorage をメモリ上の実装に差し替える。 */
export function installStorage(): void {
  for (const [name, storage] of [
    ['localStorage', memoryLocalStorage],
    ['sessionStorage', memorySessionStorage],
  ] as const) {
    try {
      Object.defineProperty(window, name, {
        value: storage,
        configurable: true,
        writable: false,
      })
    } catch {
      // 差し替えられない環境では本物の storage をそのまま使う
    }
  }
}

/**
 * ネイティブが注入した受信機情報を web-bml の NVRAM に書く。
 *
 * Web 版と同じく、値は base64 にした生のバイト列 (zipcode = 7 桁の数字、
 * prefecture = 1 バイト、regioncode = 2 バイト)。
 */
export function seedReceiverInfo(receiverInfo: { [name: string]: string }): void {
  for (const [name, value] of Object.entries(receiverInfo)) {
    memoryLocalStorage.setItem(`${RECEIVER_INFO_KEY_PREFIX}${name}`, value)
  }
}

/** 端末に保存した NVRAM を戻し、以後の書き込みを `listener` に伝える。 */
export function restoreStorage(saved: { [key: string]: string }, listener: ChangeListener): void {
  for (const [key, value] of Object.entries(saved)) {
    memoryLocalStorage.entries().set(key, value)
  }
  persist = listener
}

/** データ放送の保存データ (NVRAM と localStorage) をすべて消す。 */
export function clearStorage(): void {
  memoryLocalStorage.clear()
  memorySessionStorage.clear()
}
