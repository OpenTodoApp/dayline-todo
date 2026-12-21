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

## Bir görev bir aygıtta eksik

- Önce değişikliği yaptığınız aygıt olmak üzere iki aygıtı da eşzamanlayın.
- İkisinin de aynı hesabı ve **Çalışma Alanı**’nı kullandığını kontrol edin.
- **Tamamlananlar**’a ve **Çöp Kutusu**’na bakın.

## Değişiklikler geç geliyor

Dayline açıkken **Canlı güncellemeler** **Bağlı** göstermelidir. Göstermiyorsa Dayline bunun yerine her 30 saniyede bir kontrol eder. Bir sunucunun önündeki bazı proxy’ler canlı güncellemeleri engeller.

> [!IMPORTANT]
> Değişiklikler beklerken bir eşzamanlama sorununu gidermek için uygulamayı silmeyin ya da çıkış yapmayın. Değişiklikleri kaybedersiniz.
