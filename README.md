# Auto Schedule — Bready Kitchen

Bready mutfağının haftalık çalışma programını otomatik oluşturan tek dosyalık web uygulaması.

## Kullanım
`index.html` dosyasını tarayıcıda aç. Kurulum veya sunucu gerekmez; veriler tarayıcının localStorage'ında saklanır.

## Özellikler
- Müsaitlik → program → kontroller → Push akışı
- Kural motoru (açılış/kapanış, cold/hot line, flattop, mentor, yedek/destek)
- Overall skill puanı (istasyon + çalışma tarzı) ve gün içi denge
- Boşluk analizi, labour cost hedefi, haftalık arşiv
- PDF çıktıları: haftalık program, beceri raporu, 1:1 kartları
- TR / EN dil desteği

## Bulut (Supabase)
Veriler Supabase'de tek satırda (`app_state`, id `main`) durur; uygulama e-posta + şifreyle açılır.
- Kurulum: `supabase/schema.sql` dosyasını Supabase SQL Editor'da çalıştır (en alttaki e-postayı değiştir).
- `index.html` içindeki `SB_URL` ve `SB_KEY` (anon key) doldurulunca bulut açılır; boşsa uygulama sadece o cihazda çalışır.
- Erişim: sadece `editors` tablosundaki e-postalar okuyup yazabilir (RLS).
- Otomatik yedek: her saat en fazla bir önceki hal `app_state_history`'e kaydedilir, 60 gün saklanır.
- Bu repoda kişisel veri yok; ekip, ücretler, puanlar ve programlar sadece bulutta durur.

## Erişim ve yetkiler
`supabase/02_access.sql` kişi bazında yetki ekler. Uygulamadaki **Erişim** sekmesinden (sadece admin) kişi eklenir ve her bölüm için Görmez / Görür / Düzenler seçilir:
program, müsaitlik, ekip bilgileri, beceri puanları, ücretler ve labour, kurallar/ayarlar, arşiv.
Veri `state_load` / `state_save` fonksiyonlarından geçer: görülemeyen bölümler sunucuda çıkarılır, sadece düzenlenebilen bölümler kaydedilir.

## Çevrimiçi ve mesajlaşma
- `supabase/03_presence.sql`: kim çevrimiçi, hangi sekmede, son görülme (sadece admin görür).
- `supabase/04_chat.sql`: uygulama içi mesajlaşma. Admin erişim verdiği herkesle, diğerleri sadece adminle yazışır.
