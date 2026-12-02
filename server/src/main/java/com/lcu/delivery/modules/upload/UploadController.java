package com.lcu.delivery.modules.upload;

import com.lcu.delivery.common.BizException;
import com.lcu.delivery.common.ErrorCode;
import com.lcu.delivery.common.Result;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;

import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;

/**
 * 图片上传（商家执照/门店照、菜品图、售后凭证都用它）。
 *
 * 当前落本地磁盘 app.upload-dir（默认 ./uploads），通过 /uploads/** 静态访问；
 * 生产换 MinIO/OSS 只要把 transferTo 那段换成 SDK 上传即可，接口和返回结构不变。
 */
@RestController
@RequestMapping("/api")
public class UploadController {

    private static final DateTimeFormatter DIR_FMT = DateTimeFormatter.ofPattern("yyyy/MM");
    private static final long MAX_SIZE = 5 * 1024 * 1024L;

    @Value("${app.upload-dir:./uploads}")
    private String uploadDir;

    /** 为空时按请求 Host 拼绝对地址（小程序 <image> 需要绝对 URL） */
    @Value("${app.public-base-url:}")
    private String publicBaseUrl;

    @PostMapping("/upload")
    public Result<Map<String, Object>> upload(@RequestParam("file") MultipartFile file,
                                              HttpServletRequest request) throws Exception {
        if (file == null || file.isEmpty()) {
            throw new BizException(ErrorCode.PARAM, "请选择要上传的图片");
        }
        if (file.getSize() > MAX_SIZE) {
            throw new BizException(ErrorCode.PARAM, "图片不能超过 5MB");
        }
        byte[] content;
        String ext;
        try {
            content = file.getBytes();
            ext = extOf(content);
        } catch (Exception e) {
            throw new BizException(ErrorCode.PARAM, "读取上传文件失败");
        }
        if (ext == null) {
            throw new BizException(ErrorCode.PARAM, "只支持 jpg / png / webp / gif 图片");
        }
        String sub = LocalDate.now().format(DIR_FMT);
        Path dir = Paths.get(uploadDir, sub).toAbsolutePath().normalize();
        Files.createDirectories(dir);
        String name = UUID.randomUUID().toString().replace("-", "") + "." + ext;
        Path target = dir.resolve(name);
        // 用已经读出的字节落盘，避免 transferTo 与前面读取流的状态冲突
        Files.write(target, content);

        String base = publicBaseUrl == null || publicBaseUrl.isBlank()
                ? request.getScheme() + "://" + request.getServerName() + ":" + request.getServerPort()
                : publicBaseUrl.replaceAll("/$", "");
        String path = "/uploads/" + sub + "/" + name;

        Map<String, Object> data = new LinkedHashMap<>();
        data.put("url", base + path);
        data.put("path", path);
        data.put("size", file.getSize());
        return Result.ok(data);
    }

    /**
     * 判定图片真实类型：以文件头的魔数为准，不信任客户端声明的 Content-Type。
     *
     * <p>安全问题：原实现是「文件名合法就用文件名，否则回退信任 Content-Type」，
     * 于是把 .php 改名/声明成 image/png 就能落盘成功（实测可绕过）。
     * 现在先读魔数，魔数不是图片一律拒绝，再决定扩展名。
     *
     * <p>实现注意：用 getBytes() 一次性取内容，不要用 getInputStream() 再 transferTo——
     * 前者不会让容器的 multipart 流进入「已消费」状态，后者在某些容器/临时文件模式下
     * 会导致后续 transferTo 抛异常并返回空响应（实测出现空 body）。
     *
     * @return 真实扩展名；不是受支持的图片则返回 null
     */
    private String extOf(byte[] all) {
        int read = all.length;
        if (read < 4) {
            return null;
        }
        // JPEG: FF D8 FF
        if ((all[0] & 0xFF) == 0xFF && (all[1] & 0xFF) == 0xD8 && (all[2] & 0xFF) == 0xFF) {
            return "jpg";
        }
        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if ((all[0] & 0xFF) == 0x89 && all[1] == 'P' && all[2] == 'N' && all[3] == 'G'
                && read >= 8
                && (all[4] & 0xFF) == 0x0D && (all[5] & 0xFF) == 0x0A
                && (all[6] & 0xFF) == 0x1A && (all[7] & 0xFF) == 0x0A) {
            return "png";
        }
        // GIF: GIF87a / GIF89a
        if (all[0] == 'G' && all[1] == 'I' && all[2] == 'F' && all[3] == '8') {
            return "gif";
        }
        // WEBP: RIFF....WEBP
        if (read >= 12 && all[0] == 'R' && all[1] == 'I' && all[2] == 'F' && all[3] == 'F'
                && all[8] == 'W' && all[9] == 'E' && all[10] == 'B' && all[11] == 'P') {
            return "webp";
        }
        return null;
    }
}
