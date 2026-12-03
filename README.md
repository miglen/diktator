# Diktator

[English](#english) · [Български](#български)

## English

Offline dictation and transcription for English and Bulgarian. Dictate into a text field, record a voice note, or transcribe an audio file. Choose **Nemotron 3.5** for live text or **Parakeet TDT v3** for text after a pause. The spoken language is detected automatically.

**[Download the macOS or Windows ZIP from Releases](https://github.com/miglen/diktator/releases).** macOS requires Apple Silicon and macOS 14 or later; the Windows build is for 64-bit Windows.

1. Extract the ZIP. On macOS, move `Diktator.app` to Applications and open it. On Windows, run `Diktator.exe` from the extracted folder and keep its DLLs beside it.
2. Select a model and click **Download model**. Nemotron is about **742 MB**; Parakeet is about **714 MB**.
3. Focus an editable text field and press **Control + Option + D** (macOS) or **Ctrl + Shift + Space** (Windows) to start dictation; press again to stop. Change the shortcut or enable launch at login in the app. Use its buttons for voice notes and audio files.

On macOS, allow Microphone and Accessibility access. If the first launch is blocked, right-click the app and choose **Open**. The macOS build is ad hoc signed but not notarized. The Windows build is unsigned and **has not yet been tested on a Windows computer**.

Recognition runs locally. There is no account, analytics, update check, or cloud transcription. The only app network request is the model download you start; Hugging Face receives that request and your IP address. After download, the app works offline. Diktator does not retain microphone audio; transcripts and model files remain on your computer.

**Build from source:** On an Apple Silicon Mac with Apple Command Line Tools, run `./macos/scripts/build.sh && ./macos/scripts/package.sh`. With the .NET 11 SDK and a Bash shell, run `./windows/scripts/package.sh` for Windows x64. The scripts fetch and verify the required NeMo-Speech.cpp SDKs. Output ZIPs are in each platform's `dist/` directory.

Diktator's code and [icon](https://github.com/miglen/diktator/blob/main/assets/Diktator.png) are [MIT licensed](https://github.com/miglen/diktator/blob/main/LICENSE). It uses [NVIDIA NeMo-Speech.cpp](https://github.com/NVIDIA/NeMo-Speech.cpp); the models have separate licenses: [Nemotron 3.5](https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b) (OpenMDW 1.1) and [Parakeet TDT v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC BY 4.0).

## Български

Офлайн диктовка и транскрипция на български и английски. Диктувайте в поле за текст, запишете гласова бележка или транскрибирайте аудиофайл. Изберете **Nemotron 3.5** за текст по време на говорене или **Parakeet TDT v3** за текст след пауза. Езикът се разпознава автоматично.

**[Изтеглете ZIP файла за macOS или Windows от Releases](https://github.com/miglen/diktator/releases).** macOS изисква Apple Silicon и macOS 14 или по-нова версия; версията за Windows е за 64-битов Windows.

1. Разархивирайте ZIP файла. Под macOS преместете `Diktator.app` в Applications и го отворете. Под Windows стартирайте `Diktator.exe` от разархивираната папка, като оставите DLL файловете до него.
2. Изберете модел и натиснете **Download model**. Nemotron е около **742 MB**, а Parakeet — около **714 MB**.
3. Поставете курсора в поле за текст и натиснете **Control + Option + D** (macOS) или **Ctrl + Shift + Space** (Windows), за да започнете диктовка; натиснете отново за спиране. Можете да смените комбинацията или да включите стартиране при влизане в системата. Бутоните в приложението служат за гласови бележки и аудиофайлове.

Под macOS разрешете достъп до микрофона и Accessibility (Достъпност). Ако първото стартиране е блокирано, щракнете с десен бутон върху приложението и изберете **Open**. Версията за macOS е подписана локално, но не е нотарирана от Apple. Версията за Windows е неподписана и **все още не е тествана на компютър с Windows**.

Разпознаването се извършва локално. Не се изисква профил; няма аналитични услуги, проверка за обновления или облачна транскрипция. Приложението се свързва с интернет само когато изрично изтеглите модел; Hugging Face получава заявката и IP адреса ви. След това приложението работи офлайн. Diktator не пази записи от микрофона; текстовете и моделите остават на вашия компютър.

**Компилиране от изходния код:** На Mac с Apple Silicon и Apple Command Line Tools изпълнете `./macos/scripts/build.sh && ./macos/scripts/package.sh`. За Windows x64 използвайте .NET 11 SDK и Bash: `./windows/scripts/package.sh`. Скриптовете изтеглят и проверяват необходимите NeMo-Speech.cpp SDK пакети. Готовите ZIP файлове са в `dist/` папката на съответната платформа.

Кодът и [иконата](https://github.com/miglen/diktator/blob/main/assets/Diktator.png) на Diktator са с [MIT лиценз](https://github.com/miglen/diktator/blob/main/LICENSE). Приложението използва [NVIDIA NeMo-Speech.cpp](https://github.com/NVIDIA/NeMo-Speech.cpp); моделите имат отделни лицензи: [Nemotron 3.5](https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b) (OpenMDW 1.1) и [Parakeet TDT v3](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (CC BY 4.0).
