<!-- keywords: veri, izleme, analiz, güvenlik, konum, takvim, şifreleme, kvkk, gdpr, kim görebilir, parola ifadesi, kurtarma anahtarı, şifreli hesap -->

# Aygıtınızdan neler çıkar

Dayline bağladığınız sunucuyla konuşur, kendine ait hiçbir hizmetle konuşmaz. Dayline hesabı, reklam ve analiz yoktur.

## Verileriniz nerede

| Veri | Nereye gider |
| --- | --- |
| Görevler, projeler ve yorumlar | Sunucunuz ve bu aygıt |
| Aradıklarınız | Bu aygıtta kalır |
| Yazarken Hızlı Ekle metni | Saptanmış olarak bu aygıtta. Yalnızca sunucuda tanıma açıkken sunucunuza gönderilir. |
| Adres araması | Sunucunuz ve onun harita sağlayıcısı |
| Konumunuz | Bu aygıtta kalır |
| Takvim etkinlikleri | Bu aygıtta kalır |
| Giriş bilgileri | Bu aygıtın Anahtar Zinciri ve sunucunuz |

Sunucunuz Cloudflare’in arkasındaysa bağlantı Cloudflare üzerinden geçer. Sunucunuzu çalıştıran kişi, üzerinde saklananlara erişebilir.

Birden fazla hesabınız varsa paylaşım menüsünün nereye kaydedebileceğini bilmesi gerekir. Bunun için Dayline, şifreli olmayan hesaplarınızın adlarını, çalışma alanlarını ve **Yeni Görevler İçin Varsayılan** ayarını bu aygıtta yalnızca Dayline’ın ve uzantılarının okuyabildiği bir klasörde tutar. Siri hangi Gelen Kutusu’nu istediğinizi sorduğunda bu adları o da alır. Şifreli hesapların adı iki durumda da asla verilmez.

Siri veya Kestirmeler ile eklediğiniz bir görev de bu klasörde bekleyebilir. Bu, görevin hesabı açık değilse ve Dayline çalışma alanının hâlâ var olduğunu sunucudan zamanında doğrulayamazsa olur. Görevin başlığı ve varsa bitiş tarihi, görev hesaba eklenene veya siz o hesaptan çıkış yapana kadar orada şifrelenmemiş olarak kalır.

## Şifreli hesaplar

Hesabınız uçtan uca şifreleme kullanıyorsa Dayline görevlerinizi yalnızca hesabın kilidini açtıktan sonra gösterir. Yeni bir oturum, örneğin Dayline’dan çıkıp yeniden açtığınızda veya sunucu değiştirdiğinizde başlar. Dayline parola ifadenizi veya kurtarma anahtarınızı kaydetmez.

- Dayline giriş yaptığınızda şifreli bir hesabı tanır. Her yeni oturumda kilidini bu aygıtta OpenTodo web uygulamasındaki parola ifadesi veya kurtarma anahtarıyla açarsınız.
- Kişisel başlıklar, notlar ve adlar eşzamanlanmadan önce aygıtta şifrelenir.
- Paylaşılan projeler düz metin olarak kalır. Dayline, kişisel içerik paylaşılan bir projeye geçmeden önce sorar ve güvenle gönderemediği değişiklikleri bekletir.
- Dayline, widget’lara ve Spotlight’a görev metni vermez. Bu yüzden orada bu metinden hiçbir şey kaydedilmez, dizine eklenmez veya önizlenmez. **Bugün** widget’ı, hesabın kilidi açıldıktan sonra yalnızca Bugün listesindeki görev sayısını alır. Bu sayı, Dayline kapansa bile gününüz bitene kadar orada kalabilir. Başka bir uygulamadan kaydettiğiniz yeni görev, Dayline onu kilidi açılmış hesaba ekleyene kadar bu aygıtta şifreli olarak bekler. Çıkış yaptığınızda bekleyen görevler silinir. Bildirimler hiçbir zaman bir görevin adını belirtmez. Hızlı Ekle’nin sunucuda tanıması ve adres arama kapalıdır, bir yerdeki hatırlatıcılar da gelmez.
- Hesabın kilidi açıldıktan sonra Dayline’daki arama, şifreli başlıkları ve notları da bulur. O zaman Siri, Kestirmeler, Mac’teki Hızlı Giriş ve Apple Watch da çalışır, ancak her görevle değil. Saat, gösterdiği görevleri kaydetmez. Dikte ettikleriniz, Siri’ye söyledikleriniz veya bir kestirmeye yazdıklarınız, Dayline bunları şifreleyebilmeden önce sistemden geçer. Paylaşırken **Metni Kopyala**, metni şifrelenmemiş olarak panoya koyar. Siz başka bir şey kopyalayana kadar diğer uygulamalar onu orada okuyabilir. Hızlı Ekle’nin yeni taslakları yalnızca bellekte tutulur ve oturum sona erdiğinde kaybolur.
- Şifrelemeyi açmak, mevcut görevleri ona taşımak ve parola ifadesini veya kurtarma anahtarını değiştirmek web uygulamasında kalır.

## Şifreli hesapların sınırları

Bu sınırlar hesabın kilidini açtıktan sonra da geçerlidir:

- Widget’lar yalnızca bir sayı gösterir. Görevleriniz Spotlight’ta görünmez ve bir yerdeki hatırlatıcılar çalmaz.
- Hesap, **Birleşik Listeler** içinde hiçbir zaman görünmez ve **Yeni Görevler İçin Varsayılan** olarak seçilemez.
- Paylaşılan bir projenin kendisinde yapacağınız değişiklik başka projeleri de etkiliyorsa OpenTodo web uygulamasını kullanın. Etkin alt projeleri olan bir projeyi arşivlemek buna örnektir. Çevrimiçiyseniz bir görevi yine de [doğrudan başka bir paylaşılan projeye](shared-projects.md) taşıyabilirsiniz.
- Yeri olan kişisel bir [yinelenen görevi](repeating-tasks.md) tamamlamak veya atlamak için OpenTodo web uygulamasını kullanın.

## Hızlı Ekle metnini aygıtta tutun

Dayline tarihleri, öncelikleri ve projeleri varsayılan olarak bu aygıtta tanır. Sunucuda tanımayı açtıysanız **Ayarlar** › **Hızlı Ekle** altında **Sunucuda tanımayı kullan**’ı kapatın. Metniniz o zaman yalnızca görevi kaydettiğinizde gönderilir. **Tarihleri, öncelikleri ve #projeleri tanı** açık kalabilir.

## Bir şeyin aktarıldığı diğer durumlar

- **Harita’da Aç**, o tek yeri Apple Harita’ya verir.
- **Sorun Bildir**, uygulama sürümü, aygıt türü ve sistem sürümü doldurulmuş olarak tarayıcınızda GitHub’ı açar.
- **Tanılamayı Kopyala**, yapıştırmanız için teknik ayrıntıları kopyalar. Bunlarda görev metni, belirteç ya da sunucu adresi yoktur.

Notlarda, yorumlarda ve görev kaynaklarında diğer uygulamalara giden bağlantılar yalnızca uygulamaya izin verdiyseniz açılır. **Ayarlar** › **Gizlilik** altındaki **Diğer Uygulamalara Bağlantılar** listesi başlangıçta boştur ve hesabınızla eşzamanlanır. Dayline bir bağlantıyı açmadan önce tam adresini gösterir ve size sorar. Bu soruyu bir uygulama için bu aygıtta kapatabilirsiniz. Dayline’ın yeniden sorması için **Bu aygıtta açmadan önce sor** seçeneğini açın. Bir uygulamayı listeden kaldırırsanız bağlantıları tüm aygıtlarınızda yeniden metne dönüşür.

Aynı genel bakışı **Ayarlar** › **Gizlilik** altında, [gizlilik politikasına](https://dayline-todo.app/privacy) bir bağlantıyla birlikte bulursunuz. Bu yardım uygulamanın bir parçasıdır ve bağlantı olmadan çalışır.
