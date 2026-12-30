# VSProBypass

Dylib nhỏ giữ cho **Video Star** (đã đổi Bundle ID khi resign) vẫn nhận **Pro** và
**QR Multi-Layer** trả preset thật — chạy được cùng với **bất kỳ dylib Pro nào**
(không phụ thuộc logic của dylib Pro cụ thể).

## Vì sao đổi Bundle ID lại lỗi?

Trong app có 4 cờ "chống sửa đổi" được gửi kèm request QR (`+[VSNetworking qrProcess:completion:]`):

| Cờ      | Được tính từ                                                        |
|---------|---------------------------------------------------------------------|
| `_fc`   | `mainBundle.bundleIdentifier` != `com.frontierdesign.videostar`      |
| `_uc`   | đường dẫn `appStoreReceiptURL` (bản sideload / receipt sandbox)      |
| `_zr`   | quét resource trong bundle tìm dấu hiệu can thiệp                    |
| `_sv`   | kiểm tra quyền sở hữu sản phẩm trong `StoreModel`                    |

Khi bất kỳ cờ nào bật:
* server trả preset giả / xoá Pro,
* `+[VSNetworking qrPath]` trả `YES` → app bỏ cache QR cục bộ, đi thẳng server,
* `-[Old_Project addNewClip...]` ngủ random 3–10 giây rồi trả về lỗi.

Ngoài ra khi resign mất entitlement **App Group**:
`NSUserDefaults initWithSuiteName:@"group.com.frontierdesign.videostarfx"` không dùng
được → một phần state Pro (lưu qua `StoreModel sharedDefaults`) biến mất.

## Dylib này sửa gì

1. `-[NSBundle bundleIdentifier]` cho `mainBundle` → luôn trả
   `com.frontierdesign.videostar` ⇒ `_fc` luôn `false`.
2. `-[NSUserDefaults initWithSuiteName:]` với suite `group.*` → nếu nil / không ghi
   được thì fallback về `standardUserDefaults` ⇒ state Pro không mất.
3. `+[NSJSONSerialization dataWithJSONObject:options:error:]` → bỏ 4 khoá
   `_fc`, `_uc`, `_zr`, `_sv` khỏi body JSON trước khi gửi đi ⇒ server không thấy cờ.
4. `+[VSNetworking qrPath]` → luôn `NO` ⇒ đi đường QR bình thường.
5. `+[VSNetworking qrProcess:completion:]` → chỉ log body để debug.

Không hook `StoreModel` hay bất cứ thứ gì của dylib Pro ⇒ kẹp chung với dylib Pro nào
cũng được.

## Build trên GitHub

### Cách A — GitHub Actions có sẵn (macOS runner, không cần Theos)

Repo đã kèm `.github/workflows/build.yml`. Chỉ cần push source lên GitHub:

* Actions sẽ chạy `make` trên `macos-14` (có sẵn Xcode + iOS SDK).
* Tải `VSProBypass.dylib` ở mục **Artifacts** của lần build.

### Cách B — Theos (Linux / macOS)

```bash
export THEOS=/opt/theos        # hoặc đường dẫn Theos của bạn
make
```

`Makefile` tự nhận Theos nếu biến `THEOS` được set, ngược lại dùng `xcrun clang`.
Kết quả: `VSProBypass.dylib` (arm64).

## Cách kẹp vào IPA

1. Copy `VSProBypass.dylib` vào `Payload/VideoStar.app/Frameworks/`
   (cùng chỗ với dylib Pro).
2. Thêm load command (ESign / Azule / insert_dylib):
   ```
   @executable_path/Frameworks/VSProBypass.dylib
   ```
3. Ký lại IPA như bình thường (dùng cùng profile/cert với dylib Pro).

## Log (debug)

* `NSLog` prefix `[VSProBypass]` → xem bằng Console.app hoặc `idevicesyslog | grep VSProBypass`.
* File: `Documents/VSProBypass.log` trong container app
  (mở bằng Filza / Files / trình quản lý file của ESign).
* Log tự xoay vòng khi > 2 MB.

Log sẽ in ra khi vào app:
```
[VSProBypass] === VSProBypass loaded (pid=...) ===
[VSProBypass] [hook] NSBundle.bundleIdentifier installed
[VSProBypass] [hook] NSUserDefaults.initWithSuiteName: installed
[VSProBypass] [hook] NSJSONSerialization.dataWithJSONObject installed
[VSProBypass] [hook] VSNetworking.qrPath installed
[VSProBypass] [hook] VSNetworking.qrProcess:completion: installed
[VSProBypass] real bundleIdentifier = <bundle id gốc sau khi sửa>
[VSProBypass] bundleIdentifier now  = com.frontierdesign.videostar
```

Lúc import QR Multi-Layer sẽ thấy:
```
[VSProBypass] +[VSNetworking qrProcess:completion:] input={_q="...", _p="m", packs="...", ...}
[VSProBypass] [JSON] strip (_fc, _uc, _zr, _sv) | body={...}
[VSProBypass] +[VSNetworking qrPath] original=1 -> forced NO
```

Nếu có dòng `NOT FOUND` → tên class/method app đã đổi (gửi log để mình chỉnh).
