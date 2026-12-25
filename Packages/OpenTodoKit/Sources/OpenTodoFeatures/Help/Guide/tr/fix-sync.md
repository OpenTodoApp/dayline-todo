<!-- keywords: eşzamanlanmıyor, eşzamanlama sorunu, takıldı, eksik görevler, reddedilen değişiklik, hata, yeniden dene, eski veriler, başarısız, eşzamanlanmamış değişiklikler, değişikliklerden vazgeç, sunucu geri yüklendi, yedek, paylaşılan proje kayboldu, korunan proje -->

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
3. **Eşzamanlanmamış Düzenlemeyi İncele** hâlâ görünüyorsa bu seçeneği seçin. Uzun bir metnin devamını okumak için **Tam Metni Göster** seçeneğini kullanın. **Metni Kopyala** metnin tamamını yalnızca bu aygıtta kopyalar.
4. İncelemede, düzenlemeyi korumak için **Vazgeç**’i ya da son eşzamanlanan değeri geri getirmek için **Düzenlemeden Vazgeç**’i seçin. İkincisi geri alınamaz ve zaten paylaşılmış bir sürümü geri çekmez.

İletide bunun yerine **Eşzamanlanmamış Değişiklikleri İncele** sunuluyorsa sonraki bölümdeki adımları izleyin. Her değişiklik incelenemez. Eşzamanlama duraklatılmış kalırsa çıkış yapmadan ya da uygulamayı silmeden önce [destek alın](get-support.md).

Bu hesaplarda yorumlar, yinelemeler ve hatırlatıcılar da eşzamanlanır. Aynısı **Başkalarına atanan görevleri göster** ve **Alt görevleri üst görevle tamamla** ayarları ile **Bugün** ve **Yaklaşan** listelerinin elle belirlenen sırası için de geçerlidir. Bazı değişiklikler, özellikle paylaşılan projelerde, henüz desteklenmiyor. Dayline bunları kaydetmez. Bunları OpenTodo web uygulamasında yapın. [Paylaşılan projelerde çalışın](shared-projects.md) ve [Bir görevi yineleyin](repeating-tasks.md) makalelerine bakın.

## Birbirine bağlı eşzamanlanmamış değişiklikler

Bazı değişikliklerden yalnızca birlikte vazgeçilebilir; örneğin çevrimdışıyken oluşturduğunuz bir görev ve alt görevleri. Bu durumda iletide **Eşzamanlanmamış Değişiklikleri İncele** sunulur.

1. **Eşzamanlanmamış Değişiklikleri İncele**’yi seçin. İnceleme her değişikliği eksiksiz olarak ve her alanın geri döneceği değeri gösterir. **Tam Metni Göster** uzun bir metni açar.
2. **Tüm Değişiklikleri Kopyala**’yı seçin ve metni güvenli bir yere yapıştırın. Kopya bu aygıtta kalır ve diğer aygıtlarınıza aktarılmaz. Başka bir uygulamaya geçtiğinizde inceleme kapanırsa yeniden açın. Hiçbir şey kaybolmaz.
3. **Tüm Değişikliklerden Vazgeç**’i seçip onaylayın. Değişiklikleri korumak için **Vazgeç**’i seçin.

Dayline bu değişikliklerin ya tümünden vazgeçer ya da hiçbirinden vazgeçmez. İncelemeyi açtığınızdan beri onlarla ilgili bir şey değiştiyse hiçbirinden vazgeçilmez. İncelemede yer alan ve yalnızca bu aygıtta bulunan bir görev kaldırılır. Vazgeçme geri alınamaz ve yalnızca bu aygıtı değiştirir. Zaten paylaşılmış hiçbir şeyi kaldırmaz. Ardından Dayline yeniden eşzamanlar ve incelenecek başka değişiklikler sunabilir.

İncelemede hiçbir şey gönderemez veya onaylayamazsınız; Dayline da bir değişikliği asla sizin yerinize onaylamaz. Paylaşılan bir projedeki değişiklik artık onaylı değilse onu kopyalayın, ondan vazgeçin ve yeniden girin. Dayline paylaşmadan önce size sorar.

## Sunucu geri yüklendikten sonra paylaşılan projeler

Bir sunucu yedekten geri yüklendiğinde hesabınız, başkalarının sizinle paylaştığı projelere erişimini kaybedebilir. Dayline bu durumda o projeleri bu aygıttan kaldırır. Listelerinizin üstünde şu ileti görünür: **Paylaşılan projeler bu aygıttan kaldırıldı.**

İleti projelerin adını vermez. Onlara hâlâ ihtiyacınız varsa projenin sahibinden veya sunucunuzun sahibinden erişim isteyin. **Kapat** yalnızca iletiyi gizler, projeleri geri getirmez. Yeniden erişiminiz olduğunda projeler sonraki eşzamanlamadan sonra görünür. Erişiminizi başka bir nedenle kaybederseniz projeler bu ileti olmadan kaybolur.

Size ait olan ve paylaştığınız projelerde durum farklıdır. Dayline geri yüklemeden sonra bir projenin hâlâ size ait olduğunu doğrulayamazsa iletide şu yazar: **Paylaşılan projeler bu aygıtta korunuyor.** **Kapat** seçeneğini seçseniz bile Dayline projeyi, içinde hiçbir şey göndermeden veya silmeden bu aygıtta tutar. Projeyi sunucuya kendiniz yeniden gönderemezsiniz. Sunucu projenin size ait olduğunu doğrularsa ileti görünmez.

Her ikisi de olduysa iletide şu yazar: **Bazı paylaşılan projeler bu aygıtta korunuyor, diğerleri kaldırıldı.** Bir proje korunurken çıkış yapmayın ve uygulamayı silmeyin. Bu aygıttaki kopyayı kaybedersiniz.

## Bir görev bir aygıtta eksik

- Önce değişikliği yaptığınız aygıt olmak üzere iki aygıtı da eşzamanlayın.
- İkisinin de aynı hesabı kullandığını ve aynı çalışma alanını açtığını kontrol edin.
- **Tamamlananlar**’a ve **Çöp Kutusu**’na bakın.

## Değişiklikler geç geliyor

Dayline açıkken **Canlı güncellemeler** **Bağlı** göstermelidir. Göstermiyorsa Dayline bunun yerine her 30 saniyede bir kontrol eder. Bir sunucunun önündeki bazı proxy’ler canlı güncellemeleri engeller.

> [!IMPORTANT]
> Değişiklikler beklerken bir eşzamanlama sorununu gidermek için uygulamayı silmeyin ya da çıkış yapmayın. Değişiklikleri kaybedersiniz.
