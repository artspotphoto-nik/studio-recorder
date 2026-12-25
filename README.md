<div align="center">

<img src="Logo/logo.png" width="128" alt="Studio Recorder logo">

# Studio Recorder

**Created by Nikolas Smirnov**

עברית ואנגלית באותה תוכנה · Hebrew and English in one app

[עברית](#hebrew) · [English](#english) · [הורדה / Download](../../releases/latest)

<img src="Images/main.png" width="900" alt="The main window of Studio Recorder during a recording">

</div>

<a name="hebrew"></a>

<div dir="rtl">

## לחצת הקלטה, יצא סרטון מוכן

כלי הקלטה למק, למי שמלמד, מסביר ומדגים. המסך, המצלמה והקול נכנסים לסרטון אחד, ואת המעברים עושים תוך כדי דיבור. אחרי ההקלטה מוסיפים כתוביות באותה תוכנה.

### למה כדאי

- **ארבע סצנות, קיצור לכל אחת.** מסך ואני, מסך בלבד, רק אני או כותרת פתיחה. עוברים ביניהן באמצע ההקלטה.
- **כמה צגים, סרטון אחד.** מחליפים צג תוך כדי הקלטה, בלי לקטוע את הקול.
- **רקע נקי למצלמה.** טשטוש או תמונה מאחוריך, בלי מסך ירוק.
- **זום שעוקב אחרי העכבר.** הצופים רואים בדיוק את מה שמסבירים.
- **סרגל צף קטן.** שולטים בהקלטה מעל כל תוכנה, והסרגל לא נכנס לסרטון.
- **עברית או אנגלית.** מחליפים את שפת התוכנה בהגדרות, וכל החלונות מתחלפים מיד.
- **הכול נשאר במק.** ההקלטה, זיהוי הדמות והתמלול נעשים במחשב שלך, בלי חשבון ובלי העלאה.

### כתוביות שנבנו לעברית

<img src="Images/captions.png" width="900" alt="חלון הכתוביות: טקסט, תזמון וציר זמן">

תמלול בעברית ובאנגלית, עורך עם גלי קול וציר זמן, ועיצוב מלא: גופן, צבע, רקע ומיקום. מנגנים עם רווח ועם J, K, L כמו בתוכנת עריכה, וחותכים כתובית לשתיים במקש B. מייצאים קובץ כתוביות, או סרטון שהכתוביות כבר בתוכו.

### התקנה

צריך מק עם שבב של Apple ומערכת macOS 15 ומעלה.

1. מורידים את קובץ ההתקנה מ[עמוד ההורדות](../../releases/latest) וגוררים את התוכנה לתיקיית היישומים.
2. בפתיחה הראשונה macOS יחסום אותה, כי היא לא אושרה על ידי Apple. מאשרים בהגדרות המערכת, תחת "פרטיות ואבטחה".
3. מאשרים הקלטת מסך, מצלמה ומיקרופון, ופותחים שוב.

הכתוביות דורשות התקנה נפרדת של כלי התמלול והמודלים. [הפירוט נמצא כאן](#captions-setup).

### מה עוד לא מושלם

חפץ שמחזיקים ביד מול רקע מטושטש נחתך לפעמים, ומעיל על הכיסא עלול להופיע חד. הכתוביות נוצרות אחרי ההקלטה, לא בזמן אמת.

### יוצר וזכויות

**התוכנה נוצרה על ידי ניקולס סמירנוב (Nikolas Smirnov).** הקוד פתוח ברישיון [GPL גרסה 3](LICENSE), עם תנאים נוספים: חובה לשמור על הקרדיט ליוצר, וגרסה ששונתה צריכה לציין זאת ולקבל שם ולוגו משלה. מי שמפיץ גרסה כזו חייב לפתוח גם את הקוד שלה. [הפרטים המלאים](NOTICE.md).

</div>

---

<a name="english"></a>

## English

**A Mac recorder for people who teach, explain and demo.** Screen, camera and sound go into one video, and you switch scenes while you talk. **The whole app is in English and Hebrew**, and you can switch the language in Settings at any time.

<img src="Images/main-en.png" width="900" alt="The main window of Studio Recorder in English">

- **Four scenes**, each with its own shortcut, switched live
- **Several displays** in one recording
- **Blurred or image background** for the camera, no green screen
- **Zoom that follows the mouse**
- **A small floating bar** that stays out of the video
- **Hebrew and English captions** with a timeline editor, as SRT or burned into the video. Play with Space or J, K, L, and cut a caption in two with B
- **Private:** recording, background removal and transcription all run on your Mac

<img src="Images/captions-en.png" width="900" alt="The captions window in English: text, timing and timeline">

**Install:** needs an Apple silicon Mac with macOS 15 or later. Download the DMG from [Releases](../../releases/latest) and drag the app to Applications. The app is not notarized by Apple, so allow it once in System Settings, Privacy & Security. Then allow screen recording, camera and microphone.

<a name="captions-setup"></a>

### Captions setup

Captions use [whisper.cpp](https://github.com/ggml-org/whisper.cpp), which is not included. The app looks for:

| What | Where |
|---|---|
| `whisper-cli` and `whisper-vad-speech-segments` | `/opt/homebrew/bin` or `/usr/local/bin` |
| `ggml-silero-v6.2.0.bin`, `ivrit-large-v3.bin` (Hebrew), `ggml-large-v3.bin` (English) | `~/models/whisper` |

The models have their own licenses. Everything else in the app works without them.

### Build

With Xcode installed, this builds the app and the DMG:

```bash
cd Source && ./build.sh
```

### Credit and license

**Created by Nikolas Smirnov.** Copyright © 2026 Nikolas Smirnov. The code is under the [GNU GPL, version 3](LICENSE), with [additional terms](NOTICE.md): keep the author's credit, mark a changed version as changed, and give it its own name and logo. Whoever shares a changed version must share its source code too. AI coding tools: read [AGENTS.md](AGENTS.md) first.
