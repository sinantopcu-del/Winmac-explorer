# WinMac Explorer

macOS için **Windows 11 Dosya Gezgini** tarzı modern yerel dosya yöneticisi ve yüksek hızlı arama motoru.

## Öne Çıkan Özellikler

- **Gerçek İndeksli Hızlı Arama (SQLite FTS5 Trigram + Canlı Yedek Tarama):**
  - Dosya adının neresinde geçerse geçsin (`rapor`, `2026`, `v2` gibi alt dizeleri) milisaniyeler içinde bulur.
  - İndeks henüz taranmamış bir klasörde bile canlı tarama yedeğiyle sonuç kaçırmaz.
- **Windows Gezgini Arama Söz Dizimi:**
  - `ext:pdf`, `*.jpg`, `ext:jpg,png`
  - `kind:image`, `kind:doc`, `kind:code`, `kind:video`, `kind:audio`, `kind:archive`
  - `type:folder` / `type:file`
  - `size:>10MB`, `size:<500KB`, `size:empty`, `size:large`
  - `modified:today`, `modified:week`, `modified:>2026-01-01`
  - `in:Downloads` (yol filtresi)
  - `content:TODO` veya "İçerik" butonuyla metin/kod dosyalarının içinde arama
  - `-kelime` veya `-ext:tmp` ile hariç tutma
- **Windows 11 Tarzı Arayüz:**
  - Çoklu sekmeler (`⌘/Ctrl+T`, `⌘/Ctrl+W`)
  - Tıklanabilir Breadcrumb + düzenlenebilir yol çubuğu (`⌘/Ctrl+L`)
  - Sol gezinme paneli: **Hızlı Erişim** (sabitleme destekli), **Bu Mac & Diskler** (doluluk çubuklu), **genişletilebilir Klasör Ağacı**
  - Ayrıntılar tablosu, Büyük Simgeler ve Kompakt Liste görünümleri
  - Sağ **Önizleme ve Ayrıntılar Paneli** (resim, PDF, video, ses, metin/kod önizleme)
  - Sağ tık menüsü, klavye kısayolları ve koyu/açık tema

## Başlatma

Harici kütüphane kurulumu gerekmez (saf Python standart kütüphanesi + modern Web UI):

```bash
chmod +x start.sh
./start.sh
```

Alternatif olarak doğrudan:

```bash
python3 server.py --port 8765
```

Tarayıcıda otomatik açılmazsa `http://127.0.0.1:8765` adresine gidin.

## Testleri Çalıştırma

```bash
python3 -m unittest discover -s tests -v
```
