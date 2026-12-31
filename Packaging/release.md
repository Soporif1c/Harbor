## Harbor 0.1.3

**Quit and Install** now closes Settings before requesting a normal quit. If you have active sessions, Harbor still asks before closing them.

Click a remote file once to select it. Double-click or choose **Download…** in the sidebar to save it. In dual-pane mode, double-click or choose **To Mac** to copy it to the folder on the left. Folders still open with one click.

**Upgrading from 0.1.1 or 0.1.2?** Enable **Update on quit** and wait for the update to be ready. Click **Done**, press ⌘Q and reopen Harbor. In these releases, **Quit and Install** may have no effect while Settings is open.

## Install Harbor on an Apple Silicon Mac

Download **Harbor.dmg** and drag Harbor to Applications. Requires macOS 14 or later. This free build is ad hoc signed and has not been notarized by Apple.

**Upgrading from 0.1.0?** Install this version manually once. Future updates use the signed ZIP. Keep GitHub CLI signed in to an account with access to this private repository. Check **Harbor → Check for Updates** to see the status. Verified updates install on normal quit. No SSH sessions are closed automatically.

## Исправление в 0.1.3

Кнопка «Выйти и установить» теперь закрывает настройки перед выходом из приложения. Если есть активные сеансы, Harbor по-прежнему просит подтвердить их закрытие.

Один щелчок выделяет файл на сервере. Чтобы сохранить его, дважды нажмите на файл или выберите «Скачать…» в боковой панели. В двухпанельном режиме двойной щелчок или кнопка «На Mac» копирует файл в левую папку. Папки открываются одним щелчком.

**Для перехода с 0.1.1 или 0.1.2** включите «Обновлять при выходе» и дождитесь сообщения о готовности обновления. Нажмите «Готово», затем ⌘Q и откройте Harbor снова. В этих версиях кнопка «Выйти и установить» может не сработать, пока открыты настройки.

## Установка на Mac с Apple Silicon

Скачайте **Harbor.dmg** и перетащите Harbor в «Программы». Требуется macOS 14 или новее. Сборка подписана локально без нотариального заверения Apple.

При переходе с 0.1.0 установите приложение вручную один раз. Для следующих обновлений нужен вход в GitHub CLI с доступом к приватному репозиторию. В меню **Harbor → Проверить обновления** можно посмотреть статус. Приложение проверяет подпись архива и устанавливает обновление при обычном выходе, без принудительного завершения SSH-сеансов.
