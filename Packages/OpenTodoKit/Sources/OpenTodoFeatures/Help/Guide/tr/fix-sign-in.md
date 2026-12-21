<!-- keywords: giriş başarısız, geçersiz belirteç, yeniden giriş yap, süresi doldu, ulaşılamıyor, cloudflare engelliyor, oturum, 401, sertifika, çalışmıyor, oidc, geçiş anahtarı, passkey, kimlik sağlayıcı, pocketid -->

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

## Geçiş anahtarları ya da kendi sağlayıcınız çalışmıyor

**Tarayıcıda Devam Et**’i seçin. Bu, sunucunuzun tüm giriş yöntemleriyle çalışır. Geçiş anahtarları ve Google, uygulamanın içindeki girişte çalışmaz; bu yüzden PocketID gibi geçiş anahtarlarıyla giriş yapan bir sağlayıcı tarayıcı gerektirir. Cloudflare ardından tarayıcıda girişi onaylamanızı isteyebilir.

## Tarayıcı sayfası takıldı

Sayfayı tarayıcıda yeniden yükleyin. İptal edip uygulamanın içinde kalan **E-posta Koduyla Giriş Yap**’ı da seçebilirsiniz. Google ve geçiş anahtarları yalnızca tarayıcıda çalışır.

## Cloudflare uygulamayı engelliyor

**Cloudflare uygulamayı engelliyor** iletisini görüyorsanız bunu yalnızca sunucu sahibi düzeltebilir. OpenTodo API’sinin geçmesine izin veren bir kurala ihtiyacı vardır.

## Hesabınız uçtan uca şifreleme kullanıyor

Sürüm 1.0 giriş yapar ancak şifreli metin için bir yer tutucu gösterir. Bkz. [Aygıtınızdan neler çıkar](privacy.md).

Sürüm 1.1 geliştirme aşamasındadır ve henüz yayımlanmadı. Giriş yaptıktan sonra OpenTodo web uygulamasındaki parola ifadesini veya kurtarma anahtarını istemesi planlanıyor. İptal ederseniz yeniden deneyebilir veya çıkış yapabilirsiniz. Dayline unutulan bir parola ifadesini sıfırlayamaz. Kurtarma anahtarınızı veya web uygulamasını kullanın.

Şifreli bir hesabı önceki bir sürümle kullandıysanız, çıkış yapıp yeniden giriş yapmadan önce bekleyen değişikliklerin eşzamanlanmasını bekleyin. Kilit açmayı atlamak için uygulamayı veya verilerini asla silmeyin.

Hâlâ takıldınız mı? [Destek alın](get-support.md).
