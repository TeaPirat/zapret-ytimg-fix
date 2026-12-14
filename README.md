# zapret-ytimg-fix

Фикс в **один клик** для проблем с загрузкой медиа и Cloudflare WARP при использовании [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube):
- **YouTube**: не грузятся превью роликов (а у части провайдеров — и аватарки каналов);
- **Discord**: картинки/вложения не грузятся или отображаются сильно размытыми (вечные заглушки);
- **Cloudflare WARP**: ошибка `CF_HAPPY_EYEBALLS_MITM_FAILURE` («подключение заблокировано») после обновления клиента до веток `2026.x`.

> Windows 10/11, PowerShell 5.1+, без сторонних утилит. Основан на идее [grusss111-ux/zapret-ytimg-fix](https://github.com/grusss111-ux/zapret-ytimg-fix), переработан для параллельного поиска быстрейших рабочих IPv4, поддержки Discord-медиа и полной автодиагностики.

---

## В чём причина проблем

- **YouTube (`i.ytimg.com`, `i1/i4/i9.ytimg.com`)**: DNS часто отдаёт IP-адреса, заблокированные на уровне TCP/IP ещё до TLS-рукопожатия — обход DPI на них не срабатывает.
- **Discord (`media.discordapp.net`, `cdn.discordapp.com`, `images-ext-1/2.discordapp.net`)**: часть адресов Cloudflare (особенно пул `.232`) и QUIC (`HTTP/3`) сильно троттлятся или не отдают файлы целиком — в клиенте видны только размытые превью-заглушки. А встроенный пункт `Update Hosts File` в `service.bat` только открывает Блокнот и требует ручного копирования.

- **Cloudflare WARP (`CF_HAPPY_EYEBALLS_MITM_FAILURE`)**: новые версии WARP (`2026.x`) переключили туннель по умолчанию на протокол **MASQUE** (`162.159.198.2:443`) и убрали переключатель протокола из графического интерфейса. Провайдеры часто блокируют эндпоинт MASQUE на уровне IP/TCP, а при отключённом `GameFilter` и отсутствии подсетей `162.159.192.0/20` в `ipset-all.txt` `zapret` не применяет обход к портам WireGuard (`500, 1701, 2408, 4500`) и DoT (`853`).

---

## Быстрый запуск (в 1 клик)

1. Перейдите в раздел **Releases** (справа на странице репозитория), откройте последний релиз и скачайте ZIP-архив из блока **Assets** (или нажмите **Code → Download ZIP**). Распакуйте в любую папку (можно прямо в папку `zapret`, но не обязательно — скрипт найдёт её сам).
2. Нажмите два раза на **[`ytimg-fix.bat`](ytimg-fix.bat)** (или **[`ytimg-fix-menu.bat`](ytimg-fix-menu.bat)**) и подтвердите автоматический запрос прав администратора (UAC; работает корректно и под встроенным `Administrator`, без зависимости от службы `Server` и без зацикливания). Если окно UAC отклонили, кликните правой кнопкой → **«Запуск от имени администратора»**.
3. Обновите YouTube через **`Ctrl+F5`**, а Discord перезагрузите через **`Ctrl+R`** (или перезапустите клиент из трея).

Готово!

---

При этом другие рабочие фронтенд-IP Google и Cloudflare стабильно отдают полные файлы без ошибок (а для WARP — переключение на WireGuard + настройка портов в `zapret`).

---

## Что делает скрипт (v2.5)

1. **Автоматически находит папку `zapret` и проверяет окружение** — проверяет текущую папку, службу Windows `zapret` (включая пути с пробелами, например `C:\Program Files\...`) и процессы `winws2.exe` / `winws.exe`. Перед поиском IP предупреждает, если включён VPN или не запущен `zapret`.
2. **Параллельно ищет самый быстрый рабочий IP для YouTube** — одновременно проверяет адреса из DNS (`www.youtube.com`, `i.ytimg.com`, `img.youtube.com`, `yt3.ggpht.com`) и резервные Google IP (флаг `--ssl-no-revoke` от сбоев OCSP/CRL + встроенный резервный .NET TLS-тест на случай проблем с `curl.exe`), выбирая самый быстрый адрес с реальным `HTTP 200` на картинку `i.ytimg.com`. Дополнительно проверяет `yt3/yt4.ggpht.com`, `yt3.googleusercontent.com`, `s.ytimg.com`, `i2/i3.ytimg.com` и добавляет только те, что реально не открываются.
3. **Параллельно ищет самый быстрый рабочий IP для Discord / Cloudflare** — проверяет расширенный пул адресов Cloudflare полной загрузкой тестового изображения **> 100 КБ** с `media.discordapp.net` (таймаут `10` сек), а затем прописывает рабочий IP для `media.discordapp.net`, `cdn.discordapp.com`, `images-ext-1/2.discordapp.net`, `discord.com`, `canary/ptb.discord.com` и `updates.discord.com`. Если один из сервисов не нашёл IP, второй всё равно применяется.
4. **Автоматически отключает конфликтующие дубликаты в `hosts` и обновляет списки `zapret`** — перед записью своего блока `# >>> ytimg-fix begin ... # <<< ytimg-fix end` комментирует старые чужие записи тех же доменов выше в `hosts` (иначе Windows берёт первую строку сверху), при необходимости добавляет `ytimg.com` / `i.ytimg.com` в `lists\list-general-user.txt`, обновляет `lists\ipset-all.txt`, сбрасывает DNS-кэш и перезапускает службу `zapret` (или напоминает перезапустить `.bat`-окно).
5. **Проверяет загрузку и проводит диагностику** — тестирует все домены YouTube и Discord (`[OK]` / `[FAIL]`), при ошибке только на `i.ytimg.com` подсказывает сменить стратегию в `zapret`, проверяет **Безопасный DNS (DoH)** в браузерах и **Windows 11**, состояние **IPv6**, активные VPN, дубликаты в `hosts` и статус **Cloudflare WARP**.
6. **Опционально чинит Cloudflare WARP (`ytimg-fix.bat warp` или пункт `4` в меню)** — переводит WARP через `warp-cli` на `WireGuard` + `warp+doh` («Трафик и DNS (HTTPS)»), добавляет подсети WARP/DNS (`162.159.192.0/20`, `188.114.96.0/22`, `162.159.36.1`, `162.159.46.1`, `1.1.1.1`, `1.0.0.1`) в `lists\ipset-all.txt`, включает точечный `GameFilter` на порты `TCP 853` и `UDP 500,854-995,1002-7559` (покрывает и резервные серверы вроде `162.159.195.3:854..995`, не затирая уже настроенные игровые диапазоны) и перезапускает службу `zapret` с автооткатом при ошибке.

> **Важно при использовании WARP:** перед подключением WARP отключайте другие VPN. Если у вас работает автопереключатель VPN/`zapret`, после отключения другого VPN подождите 15–20 секунд, чтобы `zapret` успел запуститься, и только потом включайте WARP. Откатить правки WARP можно командой `ytimg-fix.bat warp-undo` (пункт `5` в меню).

---

## Если не помогло — проверь 4 вещи

1. **Смените стратегию в `zapret` (если `i1/i4/i9.ytimg.com` `[OK]`, а `i.ytimg.com` `[FAIL]`):**
   Некоторые провайдеры режут конкретно SNI `i.ytimg.com`, и подбор IP тут не поможет. Откройте `service.bat` самого `zapret`, переключите стратегию (попробуйте `general (SIMPLE FAKE)`, `ALT`, `ALT2` или `FAKE TLS AUTO`) и запустите `ytimg-fix.bat` ещё раз.
2. **Отключите Безопасный DNS (DoH) в браузере и в Windows 11:**
   Если включён сторонний DoH в браузере или шифрование DNS в настройках адаптера Windows 11, система **игнорирует файл `hosts`**.
3. **Отключите сломанный IPv6 (если диагностика предупредила об этом):**
   `Win+R` → `ncpa.cpl` → свойства активного адаптера → снимите галочку с **IP версии 6 (TCP/IPv6)**.
4. **Перезапустите `.bat`-окно `zapret` и сбросьте кэш браузера/Discord:**
   - Если `zapret` запущен не службой, а через `general*.bat` — закройте и откройте его окно заново.
   - В Chrome / Edge: `chrome://net-internals/#dns` → **Clear host cache**, затем `Ctrl+F5` на YouTube (для Discord — `Ctrl+R` или перезапуск из трея).
   - Если всё равно не работает — выберите в меню пункт **`6` (`ytimg-fix.bat check`)** и приложите вывод в Issue.

---

## Откат изменений (в 1 клик)

Дважды кликните по **[`ytimg-fix-remove.bat`](ytimg-fix-remove.bat)** (или запустите `ytimg-fix.bat remove`).
Скрипт удалит из `hosts` только свой блок `# >>> ytimg-fix begin ... # <<< ytimg-fix end`, удалит задачу автолечения (если ставилась), сделает резервную копию и сбросит DNS-кэш.

Резервные копии сохраняются рядом с файлами:
- `C:\Windows\System32\drivers\etc\hosts.bak-*`
- `<папка zapret>\lists\ipset-all.txt.bak-*`

---

## Дополнительные режимы запуска

Все режимы (включая включение и выключение автозапуска) доступны без командной строки через интерактивное меню — просто дважды кликните **[`ytimg-fix-menu.bat`](ytimg-fix-menu.bat)**.

Либо из командной строки в папке со скриптом:

```bat
ytimg-fix.bat                   :: Подобрать быстрейшие IP и починить YouTube + Discord
ytimg-fix.bat youtube           :: Починить только YouTube
ytimg-fix.bat discord           :: Починить только Discord
ytimg-fix.bat warp              :: Починить Cloudflare WARP (WireGuard + порты в zapret)
ytimg-fix.bat warp-undo         :: Откатить настройки Cloudflare WARP и zapret
ytimg-fix.bat check             :: Проверить загрузку медиа и диагностику без изменений
ytimg-fix.bat dryrun            :: Показать выбранные IP и план правок, ничего не меняя
ytimg-fix.bat autostart         :: Добавить автопроверку при входе в Windows (самолечение, работает и с кириллицей в пути)
ytimg-fix.bat autostart-remove  :: Удалить задачу автопроверки из Планировщика
ytimg-fix.bat remove            :: Полностью удалить блок ytimg-fix из hosts
```

Флаги PowerShell при прямом запуске [`ytimg-fix.ps1`](ytimg-fix.ps1):
`-YouTubeOnly`, `-DiscordOnly`, `-FixWarp`, `-UndoWarp`, `-Check`, `-DryRun`, `-Remove`, `-AutoHeal`, `-InstallTask`, `-RemoveTask`, `-ZapretDir "C:\path\to\zapret"`, `-NoRestart`.

---

## Ограничения

- Пункты `Update Hosts File` и `Update IPSet List` в `service.bat` самого zapret перезаписывают эти файлы — после их запуска просто кликните `ytimg-fix.bat` ещё раз (либо включите `ytimg-fix.bat autostart`).
- Если вы запускаете zapret через `.bat`-файл (например `general.bat`), а не как службу Windows, после применения фикса перезапустите окно zapret вручную.

---

## Благодарности и лицензия

- [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube)
- [grusss111-ux/zapret-ytimg-fix](https://github.com/grusss111-ux/zapret-ytimg-fix)

Распространяется под лицензией [MIT](LICENSE).
