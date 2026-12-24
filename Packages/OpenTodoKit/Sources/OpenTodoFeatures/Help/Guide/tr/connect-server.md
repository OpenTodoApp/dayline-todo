<!-- keywords: giriş, giriş yap, api belirteci, api token, belirteç, cloudflare, url, adres, hesap, http, https, hizmet belirteci, çıkış yap, oidc, geçiş anahtarı, passkey, kimlik sağlayıcı, pocketid, keycloak, authentik, sunucu değiştir, sunucu ekle, birleşik listeler -->

# Sunucunuzu bağlayın

İki şeye ihtiyacınız var: OpenTodo’yu tarayıcıda açtığınız adres ve OpenTodo web uygulamasından bir API belirteci.

Uçtan uca şifreleme kullanıyorsanız OpenTodo web uygulamasındaki parola ifadesini veya kurtarma anahtarını hazır bulundurun. Dayline bunu giriş yaptıktan sonra ve her yeni oturumda ister. [Aygıtınızdan neler çıkar](privacy.md) makalesi neyin şifrelendiğini ve şifreli hesaplarda neyin kullanılamadığını açıklar.

## Belirteç oluşturun

1. OpenTodo’yu tarayıcınızda açın.
2. *Settings › Integrations › API tokens* bölümüne gidin.
3. *Full access* yetkisiyle bir belirteç oluşturun ve kopyalayın. Salt okunur bir belirteç değişikliklerinizi kaydedemez.

## Giriş yapın

1. Dayline’da **Sunucu Bağla**’yı seçin.
2. **Sunucu adresi** alanına örneğin `opentodo.example.com` yazın ve **Devam**’ı seçin.
3. Belirtecinizi **API Belirteci** alanına yapıştırın ve **Giriş Yap**’ı seçin.

> [!IMPORTANT]
> Dayline `http://` adreslerini yalnızca yerel ağlarda destekler. HTTP, belirtecinizi ve görevlerinizi şifrelemeden gönderir. Mümkün olduğunda HTTPS kullanın. HTTP için belirteç ekranındaki adresi kontrol edin ve bağlantıya yalnızca güvenilir bir ağda izin verin. Adres ekranına geri dönerseniz Dayline yeniden sorar.

Ardından Dayline görevlerinizin bir kopyasını bu aygıta yükler. Bu adımları her iPhone, iPad ya da Mac’te tekrarlayın. Apple Watch, iPhone’unuzda seçili olan hesabı kullanır.

## Sunucunuzu Cloudflare Access koruyorsa

Dayline korumayı fark eder ve nasıl geçileceğini sorar. **Tarayıcıda Devam Et**, girişi tarayıcınızda açar. Bu, sunucunuzun tüm giriş yöntemleriyle çalışır; örneğin Google, GitHub, geçiş anahtarları ya da PocketID, Authentik veya Keycloak gibi kendi kimlik sağlayıcınız. **E-posta Koduyla Giriş Yap**, girişi uygulamanın içinde açar ve e-postayla tek kullanımlık bir PIN gönderilir. Sunucu sahibinden bir hizmet belirteci aldıysanız **Hizmet Belirteci Kullan**’ı seçin. Sonrasında yine OpenTodo belirtecinize ihtiyacınız olur.

## Birden fazla sunucu kullanın

iPhone’da ve iPad’de **Ayarlar** › **Hesap ve Sunucu** bölümünü açın ve **Sunucu Ekle…**’yi seçin. Mac’te *Dosya* › **Sunucu Ekle…**’yi seçin. Ardından aynı şekilde giriş yapın. Dayline yeni sunucuyu hemen açar.

Geçiş yapmak için sunucularınızın bulunduğu menüyü kullanın. Menünün yeri için [Yolunuzu bulun](find-your-way.md) makalesine bakın. Başka bir sunucuya geçmek tüm pencereleri değiştirir. Henüz eşzamanlanmamış değişiklikler kendi sunucusuna ait kalır. Dayline o sunucuyu eşzamanlayana kadar bu aygıtta kalırlar. Örneğin o sunucuyu yeniden seçtiğinizde eşzamanlanırlar.

Belirli bir saatteki hatırlatıcılar, hangisi seçili olursa olsun tüm sunucularınızdan gelebilir. **Hatırlatıcılar** açıksa ve bildirimlere izin verildiyse Dayline, onu açtığınızda ve sistem arka planda yenilenmesine izin verdiğinde diğer sunucularınızı da eşzamanlar, ama sürekli değil. Bu yalnızca oturumunuzun hâlâ açık olduğu, şifreleme kullanmayan hesaplar için geçerlidir. Daha fazla bilgi için [Hatırlatıcı alın](reminders.md) makalesine bakın.

Sunucularınızın bulunduğu menüdeki **Sunucuları Yönet…**, tüm sunucularınızı gösteren **Ayarlar** › **Hesap ve Sunucu** bölümünü açar. Orada yeniden giriş yapabilir veya bir sunucuya kendi istediğiniz adı verebilirsiniz. Bu adlar bu aygıtta kalır ve sunucuda hiçbir şeyi değiştirmez.

**Birleşik Listeler** birden fazla sunucudaki görevleri bir arada gösterir. iPhone’da ve iPad’de aynı menüden, Mac’te kenar çubuğundaki **Favoriler** altından ya da *Görüntü* menüsünden açın. En az iki sunucu gerekir ve seçili hesap şifreleme kullanmamalıdır. Şifreli hesaplar burada hiçbir zaman görünmez. Bir sunucu yeniden giriş istiyorsa, onu seçip yeniden giriş yapana kadar görevleri gizli kalır.

“Gelen Kutusu” veya “Yaklaşan” gibi bir liste seçin ya da bir görev arayın. “Yeni Görünüm”, seçtiğiniz çalışma alanlarını kendi verdiğiniz bir adla kaydeder. Bu görünümü kullanırken listeler ve arama yalnızca o çalışma alanlarını kapsar. Görünümler bu aygıtta kalır.

Seçili olmayan sunucular, son eşzamanlama zamanıyla birlikte “Yerel kopya” olarak gösterilir. “Yenile” bu kopyaları yeniden okur ama sunuculara bağlanmaz. Başka bir sunucudaki görevi açtığınızda tüm pencereler o sunucuya geçer ve o sunucu eşzamanlanır.

Görev eklemek için “Yeni Görev”i, ardından sunucuyu ve çalışma alanını seçin. **Ayarlar** › **Hızlı Ekle** altında **Yeni Görevler İçin Varsayılan** ayarını belirlediyseniz veya yalnızca bir çalışma alanı gösteriliyorsa Hızlı Ekle doğrudan orada açılır. Başka bir sunucuya eklemek de tüm pencereleri değiştirir. Yazmaya başlamadan önce üstteki sunucuyu ve çalışma alanını kontrol edin. Bunları yalnızca Hızlı Ekle boşken değiştirebilirsiniz.

## Çıkış yapın

Bir hesabı kaldırmak için sunucusuna geçin ve bekleyen değişikliklerin eşzamanlanmasını bekleyin. Ardından **Ayarlar** › **Hesap ve Sunucu** altında **Çıkış Yap…**’ı seçin. Birden fazla sunucunuz varsa önce oradaki listede açık olan sunucuyu seçin. Yalnızca bu hesap ve bu aygıttaki kopyası kaldırılır. Sunucuda zaten bulunanlar orada kalır, diğer sunucularınız bağlı kalır. Gönderilmemiş değişiklikler varsa Dayline önce sizi uyarır.

> [!IMPORTANT]
> Çıkış yaptığınızda yalnızca bu aygıtta bulunan projeler de silinir. Sunucu geri yüklendikten sonra Dayline, size ait olan ve paylaştığınız bir projenin hâlâ size ait olduğunu doğrulayamayabilir. Bu durumda iletiyi kapatsanız bile projeyi, içinde hiçbir şey göndermeden veya silmeden bu aygıtta tutar. Bekleyen değişiklik olmasa bile bu kopya tek kopya olabilir. [Eşzamanlama sorunlarını giderin](fix-sync.md) makalesine bakın.

Bağlı sunucular arasında geçiş yaptığınızda her kopya bu aygıtta kalır. Ancak başka bir hesabın belirteciyle yeniden giriş yapıp geçişi onaylarsanız o hesap mevcut hesabın yerini alır. Dayline bu durumda önceki hesabın kopyasını, çıkış yaptığınızda olduğu gibi siler.

Giriş yapamıyor musunuz? [Giriş sorunlarını giderin](fix-sign-in.md) makalesine bakın.
