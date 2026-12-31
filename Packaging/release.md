## What's new in 0.1.2

- Switching between horizontal and vertical splits keeps terminal output visible.
- Click once to select a server and twice to connect.
- Remote files open on the right and follow `cd` with OSC 7 or Ubuntu-style shell titles. Both preferences are optional. **SFTP** still opens two file panes.
- Right-click a server to update Ubuntu, reboot or run a saved snippet. Review the target and command before each one-time run.

**From 0.1.1**, choose **Harbor → Check for Updates**, quit normally when ready and reopen Harbor.

## Install Harbor on an Apple Silicon Mac

Download **Harbor.dmg** and drag Harbor to Applications. Requires macOS 14 or later. This free build is ad hoc signed and has not been notarized by Apple.

**Upgrading from 0.1.0?** Install this version manually once. Future updates use the signed ZIP. Keep GitHub CLI signed in to an account with access to this private repository. Check **Harbor → Check for Updates** to see the status. Verified updates install on normal quit. No SSH sessions are closed automatically.

## Что нового в 0.1.2

- При смене направления разделения текст терминала остаётся видимым.
- Один щелчок выделяет сервер, двойной подключает.
- Файлы справа следуют за `cd`, если оболочка передаёт OSC 7 или заголовок в формате Ubuntu. Видимость панели и слежение настраиваются отдельно. Кнопка **SFTP** открывает две панели.
- В меню сервера появились обновление Ubuntu, перезагрузка и свои команды из сниппетов. Перед запуском проверьте адрес и команду.

В **0.1.1** выберите **Harbor → Проверить обновления**. Когда обновление будет готово, завершите работу приложения и откройте его снова.

## Установка на Mac с Apple Silicon

Скачайте **Harbor.dmg** и перетащите Harbor в «Программы». Требуется macOS 14 или новее. Сборка подписана локально без нотариального заверения Apple.

При переходе с 0.1.0 установите приложение вручную один раз. Для следующих обновлений нужен вход в GitHub CLI с доступом к приватному репозиторию. В меню **Harbor → Проверить обновления** можно посмотреть статус. Приложение проверяет подпись архива и устанавливает обновление при обычном выходе, без принудительного завершения SSH-сеансов.
