# MojiDeck 0.4.0 本地检索

## 数据和生命周期

启动时 LibraryStore 在单一事务内升级到 SQLite v4，为旧 media 记录补齐 local_index。新导入的图片由 SQLite 触发器创建索引行。重复导入沿用已完成的索引，修复原图会重新排队。最近删除中的条目保留索引并暂停处理。原图、OCR、向量和失败信息均位于本机，SQLite 未额外加密。清理缩略图缓存不会删除索引。

IndexController 用一个 utility 优先级任务逐张处理，由应用启动、导入、图库变更和用户操作唤醒。工作完成后退出。OCR 和向量各有独立的提交点和错误字段，结果与错误均为 NULL 时该步仍待执行，空字符串表示 OCR 成功但没有识别到文字。部分索引加速查找待办项。暂停状态保存在数据库，暂停时允许当前步骤结束。意外退出时只会重做未提交部分。失败后继续其他步骤，用户可以只重试失败项。修复、重建或模型修订号变化会替换任务令牌，过期结果不会写回。

## 图文模型和设备

- 模型基于 [OFA-Sys 的 Chinese-CLIP ViT-B/16 固定版本](https://huggingface.co/OFA-Sys/chinese-clip-vit-base-patch16/tree/36e679e65c2a2fead755ae21162091293ad37834)。转换脚本、词表及两套 Core ML 模型都在工程中。附带[上游项目许可](https://github.com/OFA-Sys/Chinese-CLIP/blob/master/MIT-LICENSE.txt)。公开分发前需单独核实权重、训练数据相关条款和示例素材的使用范围。
- 静态图取一帧，动图最多取首、中、尾三帧，按帧释放临时对象。[Vision OCR](https://developer.apple.com/documentation/vision/vnrecognizetextrequest) 最长边 1280 像素，优先选择系统支持的简繁中文和英文。结果去重后限制为 8192 字符。图像编码最长边先降到 448，再转换为 224 × 224 RGB。多帧先分别归一化，累加后再次归一化。
- 中文 WordPiece 分词使用同一版本的词表，含起止标记最多 52 个 token。两侧输出 512 维单位向量。图像端和文本端由两个 actor 管理。图片编码器在队列排空和暂停后释放，文本端缓存最近一次查询，推理空闲 25 秒后卸载。收到内存压力时清理模型和缩略图缓存。
- 在 Apple Silicon 上先用 [cpuAndNeuralEngine](https://developer.apple.com/documentation/coreml/mlcomputeunits/cpuandneuralengine)，加载或预测失败时切换到 [all](https://developer.apple.com/documentation/coreml/mlcomputeunits/all) 自动调度。Intel 直接使用 all。MLComputePlan 报告的是首选设备，实际调度受系统影响。

## 搜索与内存

输入防抖后先展示文字匹配，向量就绪时再融合排序。查询为空时保留原有图库排序。文本查询跨分类检索，管理窗口额外应用当前角色、收藏或其他筛选。未索引的条目也能按文件名和标签查找。

1. 最多取 16 个空白分隔的词。每词精确命中角色、标签、别名等记 100 分，字段包含记 72 分，OCR 去空白后包含记 52 分。所有词命中才取平均分。
2. 已命中的图片叠加最多 12 分的向量相似度加分。纯语义结果要求余弦相似度至少 0.35，并距纯语义最佳值不超过 0.045，最多展示 48 条。此阈值基于小样本设定，可能漏掉风格化图像和罕见梗图。
3. 使用次数加分为 min(6, 2 × log1p(count))。无内容命中时不会因频率而入选。同分的字面图片结果优先置顶和近期使用项。
4. 向量按每条 2048 字节 Float32 BLOB 存储。相似度计算逐行复用缓冲区，避免将全库向量驻留内存。候选集周期性裁剪。查询仍为线性扫描，大图库应继续测量检索延迟。

## 重新导出模型

正常构建无需转换或联网。需要复现时，将上述固定版本中的 pytorch_model.bin、config.json、preprocessor_config.json、vocab.txt 放入 .build/cnclip/。准备 Python 3.12 环境及 torch 2.7.1、transformers 4.46.3、coremltools 9.0、numpy 1.26.4。运行 `python Tools/export_encoders.py`，脚本先检查原始权重 SHA-256。使用 Float16 计算和对称 Int8 权重量化，文本端用有限的 -10000 屏蔽 padding，避免半精度溢出。更改权重、预处理或向量空间时应同步更新 IndexStore.swift 中的 revision 并重新运行推理测试。
