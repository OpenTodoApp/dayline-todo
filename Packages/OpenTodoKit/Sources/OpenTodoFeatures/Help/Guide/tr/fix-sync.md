<!-- keywords: eşzamanlanmıyor, eşzamanlama sorunu, takıldı, eksik görevler, reddedilen değişiklik, hata, yeniden dene, eski veriler, başarısız -->

# Eşzamanlama sorunlarını giderin

Bir şey eşzamanlanmadığında Dayline listenizin üstünde bir ileti gösterir. Ayarlardaki durumla başlayın.

## Durumu kontrol edin

1. **Ayarlar** › **Eşzamanlama**’yı açın.
2. **Durum** ve **Son sorun**’a bakın.
3. **Şimdi Eşzamanla**’yı seçin.

| Durum | Ne yapmalı |
| --- | --- |
| **Çevrimdışı** | İnternete bağlanın. Değişiklikleriniz korunur. |
| **Sunucuya ulaşılamıyor** | OpenTodo’nun tarayıcınızda açılıp açılmadığını kontrol edin. Dayline denemeye devam eder. |
| **Giriş bekleniyor** | [Yeniden giriş yapın](fix-sign-in.md). |
| **Eşzamanlanmadı** | **Başarısız Değişiklikleri Yeniden Dene**’yi seçin. |

## Sunucu sürümü çok eski

Dayline yeniden bağlandığınızda OpenTodo sürümünü tekrar kontrol eder. Sunucu 1.6.0’dan eski bir sürüm bildirirse bekleyen değişiklikleriniz bu aygıtta kalır. Sunucu sahibinden OpenTodo’yu güncellemesini isteyin, sonra iletideki **Yeniden Dene**’yi ya da Ayarlar’daki **Şimdi Eşzamanla**’yı seçin.

## Ad değişikliği eşzamanlanmadı

Bir projenin, bölümün ya da etiketin artık şifreli bir adı varsa Dayline sunucudaki adı korur. **Göster…**’i, sonra **Adı Kopyala**’yı seçin. Değişikliğinizi kilidi açılmış OpenTodo web uygulamasına yapıştırabilirsiniz.

## Sunucu bir değişikliği reddetti

Bu, paylaşılan bir projedeki rolünüz değiştiğinde olabilir. Değişikliğinizi sunucunun sürümüyle karşılaştırmak için iletiyi açın. İhtiyacınız olan her şeyi kopyalayın, sonra **Sunucunun Sürümünü Koru…**’yu seçin.

## Şifreli eşzamanlama duraklatılmış

Bu, uçtan uca şifreleme kullanan hesaplar için geçerlidir. Dayline bir değişikliği gönderemezse tüm hesap için değişiklik göndermeyi durdurur ve altta **Şifreli eşzamanlama duraklatıldı** görünür. Değişiklikleriniz bu aygıtta kalır. Neden, şifreli eşzamanlamanın desteklemediği daha eski bir düzenlemeyse Dayline sunucudan değişiklik almaya devam edebilir. Diğer nedenlerde bu her zaman mümkün değildir.

1. İletideki nedeni okuyun. Neden proje erişimiyse OpenTodo web uygulamasında rolünüzü kontrol edin. Bir değişiklik çok büyükse görevin başlığını veya notlarını kısaltın.
2. **Yeniden Dene**’yi seçin.
3. **Eşzamanlanmamış Düzenlemeyi İncele** hâlâ sunuluyorsa önce tam metni görevden kopyalayın. İnceleme yalnızca metnin başını gösterebilir.
4. İncelemede, düzenlemeyi korumak için **Vazgeç**’i ya da son eşzamanlanan değeri geri getirmek için **Düzenlemeden Vazgeç**’i seçin. İkincisi geri alınamaz ve zaten paylaşılmış bir sürümü geri çekmez.

Her değişiklik incelenemez. Eşzamanlama duraklatılmış kalırsa çıkış yapmadan ya da uygulamayı silmeden önce [destek alın](get-support.md).

Bu hesaplarda bazı denetimler yoktur ya da kapalıdır, çünkü şifreli eşzamanlama bunları henüz desteklemiyor. Yorum yazmak, hatırlatıcıları değiştirmek, yineleme ayarlamak ve yinelenen görevleri tamamlamak veya atlamak için OpenTodo web uygulamasını kullanın. Dayline’da **Başkalarına atanan görevleri göster** ve **Alt görevleri üst görevle tamamla** ayarlarını, **Bugün** ve **Yaklaşan** listelerinin elle belirlenen sırasını da değiştiremezsiniz.

## Bir görev bir aygıtta eksik

- Önce değişikliği yaptığınız aygıt olmak üzere iki aygıtı da eşzamanlayın.
- İkisinin de aynı hesabı ve **Çalışma Alanı**’nı kullandığını kontrol edin.
- **Tamamlananlar**’a ve **Çöp Kutusu**’na bakın.

## Değişiklikler geç geliyor

Dayline açıkken **Canlı güncellemeler** **Bağlı** göstermelidir. Göstermiyorsa Dayline bunun yerine her 30 saniyede bir kontrol eder. Bir sunucunun önündeki bazı proxy’ler canlı güncellemeleri engeller.

> [!IMPORTANT]
> Değişiklikler beklerken bir eşzamanlama sorununu gidermek için uygulamayı silmeyin ya da çıkış yapmayın. Değişiklikleri kaybedersiniz.
