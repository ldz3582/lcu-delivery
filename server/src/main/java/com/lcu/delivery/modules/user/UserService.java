package com.lcu.delivery.modules.user;

import com.lcu.delivery.common.BizException;
import com.lcu.delivery.common.Crypto;
import com.lcu.delivery.common.ErrorCode;
import com.lcu.delivery.modules.user.entity.User;
import com.lcu.delivery.modules.user.mapper.UserMapper;
import org.springframework.stereotype.Service;

import java.time.LocalDateTime;

@Service
public class UserService {

    private final UserMapper userMapper;
    private final Crypto crypto;

    public UserService(UserMapper userMapper, Crypto crypto) {
        this.userMapper = userMapper;
        this.crypto = crypto;
    }

    public User require(Long id) {
        User user = userMapper.selectById(id);
        if (user == null || (user.getDeletedAt() != null)) {
            throw new BizException(ErrorCode.NOT_FOUND, "用户不存在");
        }
        return user;
    }

    /** 手机号：展示用掩码 + 落库用 AES/GCM 密文（需求 9.4 手机号加密存储）。 */
    public void bindPhone(Long userId, String phone) {
        User user = require(userId);
        String p = phone == null ? "" : phone.trim();
        // 中国大陆手机号：1 开头 + 第二位 3-9 + 共 11 位数字。
        // 此前不做校验，任意字符串（"abc"、空串）都会被加密落库，
        // 前端展示成掩码也看不出错，等真机发短信才会暴露。
        if (!p.matches("^1[3-9]\\d{9}$")) {
            throw new BizException(ErrorCode.PARAM, "请输入正确的 11 位手机号");
        }
        user.setPhoneMask(Crypto.maskPhone(p));
        user.setPhoneEnc(crypto.encrypt(p));
        user.setUpdatedAt(LocalDateTime.now());
        userMapper.updateById(user);
    }

    public void updateProfile(Long userId, String nickname, String avatar) {
        User user = require(userId);
        if (nickname != null && !nickname.isBlank()) {
            String n = nickname.trim();
            if (n.length() > 32) {
                throw new BizException(ErrorCode.PARAM, "昵称最多 32 个字符");
            }
            user.setNickname(n);
        }
        if (avatar != null) {
            if (avatar.length() > 512) {
                throw new BizException(ErrorCode.PARAM, "头像地址过长");
            }
            user.setAvatar(avatar);
        }
        user.setUpdatedAt(LocalDateTime.now());
        userMapper.updateById(user);
    }

    public void upgradeRole(Long userId, String role) {
        User user = require(userId);
        user.setRole(role);
        user.setUpdatedAt(LocalDateTime.now());
        userMapper.updateById(user);
    }
}
