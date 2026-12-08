# zapret-ytimg-fix

Фикс в **один клик** для проблемы, когда при работающем [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) сам YouTube и видео открываются, а **превью роликов не грузятся**.

> Подходит для Windows 10/11 (PowerShell 5.1+, без сторонних утилит). Форк идеи [grusss111-ux/zapret-ytimg-fix](https://github.com/grusss111-ux/zapret-ytimg-fix) с автоматическим подбором реально рабочего IP по HTTPS, автопоиском папки zapret и поддержкой всех проблемных поддоменов `ytimg`.

---

## В чём причина

Превью роликов загружаются с отдельных доменов `i.ytimg.com`, `i1.ytimg.com`, `i4.ytimg.com`, `i9.ytimg.com`.
Во многих регионах DNS отдаёт для них IP-адреса (например, пул `142.251.144-149.6`, `192.178.40-41.6`), которые блокируются на уровне TCP/IP ещё до начала TLS-рукопожатия — поэтому обычный обход DPI на них не срабатывает.
При этом другие фронтенд-серверы Google (в том числе IP от `www.youtube.com`) продолжают отдавать те же превью с кодом `HTTP 200 OK`.

---

## Быстрый запуск (в 1 клик)

1. Перейдите в раздел **Releases** (справа на странице репозитория), откройте последний релиз и скачайте ZIP-архив из блока **Assets** (или нажмите **Code → Download ZIP**). Распакуйте в любую папку (можно прямо в папку `zapret`, но не обязательно — скрипт найдёт её сам).
2. Нажмите два раза на **[`ytimg-fix.bat`](ytimg-fix.bat)** и подтвердите запрос прав администратора (UAC).
3. Откройте YouTube в браузере и обновите страницу через **`Ctrl+F5`**.

Готово!

---

## Что именно делает скрипт

1. **Находит папку `zapret`** — проверяет текущую папку, установленную службу `zapret` и запущенные процессы `winws2.exe` / `winws.exe`.
2. **Ищет рабочий IPv4** — перебирает адреса из DNS (`i.ytimg.com`, `www.youtube.com`, `img.youtube.com`, `yt3.ggpht.com`) и резервные Google IP, проверяя каждый **реальным HTTPS-запросом** (`curl.exe` → `HTTP 200 OK` на картинку `i.ytimg.com`), а не только открытостью порта 443.
3. **Обновляет системный `hosts`** — делает резервную копию `hosts.bak-YYYYMMDD-HHMMSS` и добавляет блок `# >>> ytimg-fix begin ... # <<< ytimg-fix end` сразу для всех 4 проблемных поддоменов:
   - `i.ytimg.com`
   - `i1.ytimg.com`
   - `i4.ytimg.com`
   - `i9.ytimg.com`
4. **Обновляет `lists\ipset-all.txt` и сбрасывает DNS** — сохраняет бэкап `ipset-all.txt.bak-*`, аккуратно дописывает выбранный IP с новой строки (если его ещё нет), выполняет `ipconfig /flushdns` и перезапускает службу `zapret` (если она запущена).
5. **Проверяет результат** — тестирует все 5 URL превью (`jpg` и `webp` на `i`, `i1`, `i4`, `i9`) без подсказки адреса и выводит `[OK]` / `[FAIL]`.

---

## Если в консоли все `[OK]`, а в браузере превью всё равно не грузятся

1. **Отключите сторонний Безопасный DNS (DNS-over-HTTPS / DoH) в браузере.**
   Если в Chrome, Edge, Яндекс.Браузере или Firefox включён DoH (Cloudflare, Google, AdGuard и т.п.), браузер **игнорирует системный файл `hosts`**. Переключите настройку DNS на «Использовать текущего поставщика услуг» (системный DNS) или выключите DoH.
2. **Сбросьте внутренний DNS-кэш браузера:**
   - В Chrome / Edge: откройте `chrome://net-internals/#dns` → нажмите **Clear host cache**, затем `Ctrl+F5` на YouTube.
3. **Если у провайдера сломан IPv6:**
   - Откройте `Win+R` → `ncpa.cpl` → свойства активного сетевого адаптера → снимите галочку с **IP версии 6 (TCP/IPv6)**.

---

## Откат изменений (в 1 клик)

Дважды кликните по **[`ytimg-fix-remove.bat`](ytimg-fix-remove.bat)** (или запустите `ytimg-fix.bat remove`).
Скрипт удалит из `hosts` только свой блок `# >>> ytimg-fix begin ... # <<< ytimg-fix end`, сделает резервную копию и сбросит DNS-кэш.

Исходные бэкапы также сохраняются рядом с изменяемыми файлами:
- `C:\Windows\System32\drivers\etc\hosts.bak-*`
- `<папка zapret>\lists\ipset-all.txt.bak-*`

---

## Дополнительные режимы запуска

Из командной строки или PowerShell доступны дополнительные режимы:

```bat
ytimg-fix.bat           :: Подобрать рабочий IP и применить фикс
ytimg-fix.bat check     :: Проверить статус службы, hosts и загрузку превью без изменений
ytimg-fix.bat dryrun    :: Показать, какой IP найден и что будет записано, ничего не меняя
ytimg-fix.bat remove    :: Удалить блок ytimg-fix из hosts
```

Флаги PowerShell при прямом запуске [`ytimg-fix.ps1`](ytimg-fix.ps1):
- `-ZapretDir "C:\path\to\zapret"` — указать папку zapret вручную
- `-NoRestart` — не перезапускать службу `zapret` автоматически
- `-Check` / `-DryRun` / `-Remove`

---

## Ограничения

- Пункты `Update Hosts File` и `Update IPSet List` в `service.bat` самого zapret перезаписывают эти файлы. После их запуска просто кликните `ytimg-fix.bat` ещё раз.
- Выбранный IP со временем может перестать отвечать — в этом случае также достаточно заново запустить `ytimg-fix.bat`.
- Если вы используете zapret через `.bat`-файл (например `general.bat`), а не как службу Windows, после применения фикса перезапустите окно zapret вручную.

---

## Благодарности и лицензия

- [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube)
- [grusss111-ux/zapret-ytimg-fix](https://github.com/grusss111-ux/zapret-ytimg-fix)

Распространяется под лицензией [MIT](LICENSE).
