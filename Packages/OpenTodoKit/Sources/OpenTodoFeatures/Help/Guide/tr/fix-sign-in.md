<!-- keywords: giriş başarısız, geçersiz belirteç, yeniden giriş yap, süresi doldu, ulaşılamıyor, cloudflare engelliyor, oturum, 401, sertifika, çalışmıyor, oidc, geçiş anahtarı, passkey, kimlik sağlayıcı, pocketid, parola ifadesi, kurtarma anahtarı, kilidi aç, şifreli hesap -->

# Giriş sorunlarını giderin

Çoğu sorun adresten, belirteçten ya da süresi dolmuş bir Cloudflare girişinden kaynaklanır. Siz sorunu giderirken görevleriniz ve gönderilmemiş değişiklikleriniz aygıtta kalır.

## Dayline sunucuyu bulamıyor

1. Aynı adresi bu aygıtın tarayıcısında açın.
2. Orada da yüklenmiyorsa sorun sunucuda ya da ağınızdadır.
3. Dayline’daki adresi kontrol edin. Herkese açık sunucular `https://` gerektirir.
4. Evdeki bir sunucu için ev ağınıza bağlanın ve sistem ayarlarında Dayline’ın yerel ağı kullanmasına izin verin.

## Belirteç çalışmıyor

Belirteci önünde ya da arkasında boşluk olmadan yeniden kopyalayın. Dayline **Bu belirteç eşzamanlayamaz** diyorsa OpenTodo web uygulamasında tüm çalışma alanları için *Full access* yetkisiyle yeni bir belirteç oluşturun.

## Dayline yeniden giriş yapmanızı istiyor

Cloudflare Access ile girişiniz, sunucu sahibinin belirlediği bir sürenin sonunda biter. İletideki **Giriş Yap**’ı seçin ve bir kez daha giriş yapın. Bu arada yaptığınız değişiklikler ardından gönderilir.

Birden fazla sunucu kullanıyorsanız hesap resminizdeki veya kenar çubuğunun en üstündeki adın yanındaki turuncu nokta, başka bir sunucunun yeniden giriş istediği anlamına gelebilir. Oradaki menüyü açın ve **Yeniden Giriş Yap…** yazan sunucuyu seçin. Dayline o sunucuya geçer ve giriş yapmanızı ister.

## Geçiş anahtarları ya da kendi sağlayıcınız çalışmıyor

**Tarayıcıda Devam Et**’i seçin. Bu, sunucunuzun tüm giriş yöntemleriyle çalışır. Geçiş anahtarları ve Google, uygulamanın içindeki girişte çalışmaz; bu yüzden PocketID gibi geçiş anahtarlarıyla giriş yapan bir sağlayıcı tarayıcı gerektirir. Cloudflare ardından tarayıcıda girişi onaylamanızı isteyebilir.

## Tarayıcı sayfası takıldı

Sayfayı tarayıcıda yeniden yükleyin. İptal edip uygulamanın içinde kalan **E-posta Koduyla Giriş Yap**’ı da seçebilirsiniz. Google ve geçiş anahtarları yalnızca tarayıcıda çalışır.

## Cloudflare uygulamayı engelliyor

**Cloudflare uygulamayı engelliyor** iletisini görüyorsanız bunu yalnızca sunucu sahibi düzeltebilir. OpenTodo API’sinin geçmesine izin veren bir kurala ihtiyacı vardır.

## Hesabınız uçtan uca şifreleme kullanıyor

Giriş yaptıktan sonra Dayline, OpenTodo web uygulamasındaki parola ifadesini veya kurtarma anahtarını ister. Bunu her yeni oturumda yeniden ister ve hesabın kilidini açmak için sunucunuza bağlantı gerekir. Bkz. [Aygıtınızdan neler çıkar](privacy.md).

İptal ederseniz görevleriniz gizli kalır. Yeniden denemek için **Kilidi Aç**’ı seçin. Bunun yerine çıkış yaparsanız henüz eşzamanlanmamış değişiklikler ve yalnızca bu aygıtta bulunan projeler kaybolur. Dayline unutulan bir parola ifadesini sıfırlayamaz. Kurtarma anahtarınızı veya web uygulamasını kullanın.

Şifreleme siz giriş yaptıktan sonra açıldıysa ya da hesabı Dayline’ın önceki bir sürümüyle kullandıysanız Dayline yeniden giriş yapmanızı isteyebilir. İletideki **Giriş Yap**’ı seçin. Önce çıkış yapmayın; yoksa henüz eşzamanlanmamış değişiklikler ve yalnızca bu aygıtta bulunan projeler kaybolur. Kilit açmayı atlamak için uygulamayı veya verilerini asla silmeyin.

Hâlâ takıldınız mı? [Destek alın](get-support.md).
