import { describe, beforeAll, afterEach, it, expect } from '@ohos/hypium';
import {
  COSStorageClass,
  CosXmlBaseService,
  CosXmlServiceConfig,
  CopyObjectRequest,
  DeleteObjectRequest,
  GetObjectArrayBufferRequest,
  HeadObjectRequest,
  PutObjectRequest,
  UploadTask,
} from '../../../../Index';
import { QCloudCredential, CredentialCallBack } from '@tencentcloud/foundation';
import { Logger } from './common/Logger';
import { TestConst } from './common/TestConst';
import { TestUtils } from './common/TestUtils';
import { FileUtils } from './common/FileUtils';

/**
 * Express / Express Lite / 冷存储的真实 COS 集成测试。
 *
 * 参考 Android 端 StorageClassIntegrationTest.java 实现。
 *
 * 需求：【SDK-鸿蒙】支持Express/ExpressLite及冷存储（含单AZ与多AZ）
 * 验收：加白用户经鸿蒙 SDK 可上传、读取、修改 Express 及冷存储对象，枚举正确透出；
 *      上传接口（含分块上传）正确携带 x-cos-storage-class 头。
 *
 * ## 桶与凭证约束（严格遵守，避免触发告警）
 *
 * | 桶常量 | region | 用途 | 允许的 storage class |
 * |---|---|---|---|
 * | NEW_COS_BUCKET_EXPRESS | ap-singapore | 单 AZ | EXPRESS / COLD（不能发 MAZ） |
 * | NEW_COS_BUCKET_EXPRESS_LITE | ap-guangzhou | 多 AZ | EXPRESS（自动转 MAZ_EXPRESS）/ MAZ_EXPRESS / MAZ_COLD |
 * | PERSIST_BUCKET | ap-guangzhou | legacy 兜底 | EXPRESS（自动转 STANDARD） |
 *
 * NEW_COS_* 桶使用 NEW_COS_SECRET_ID/SECRET_KEY（UIN 100035993071，AppID 1324958141）。
 * PERSIST_BUCKET 沿用 SECRET_ID/SECRET_KEY。
 *
 * ## 关键行为（与 Android 参考对齐）
 *
 *  - 多 AZ 桶上传 EXPRESS，后端自动转为 MAZ_EXPRESS；
 *  - 单 AZ COLD 发往 EXPRESS 桶（ap-singapore）；
 *  - 修改存储类型走 CopyObject 自拷贝 + x-cos-metadata-directive: Replaced；
 *  - STANDARD 对象的 HeadObject 响应可能不含 x-cos-storage-class 头；
 *  - 所有上传/拷贝的对象通过 afterEach 统一清理。
 */

// ================================================================
// 模块级常量与状态（ArkTS 不支持嵌套函数，辅助函数全部提到模块级）
// ================================================================

const DATA_SIZE = 1024;

const newCosCredential: CredentialCallBack = (request) => {
  return new Promise<QCloudCredential>((resolve) => {
    const credential = new QCloudCredential();
    credential.secretID = TestConst.NEW_COS_SECRET_ID;
    credential.secretKey = TestConst.NEW_COS_SECRET_KEY;
    resolve(credential);
  });
};

const legacyCredential: CredentialCallBack = (request) => {
  return new Promise<QCloudCredential>((resolve) => {
    const credential = new QCloudCredential();
    credential.secretID = TestConst.SECRET_ID;
    credential.secretKey = TestConst.SECRET_KEY;
    resolve(credential);
  });
};

let expressService: CosXmlBaseService;
let expressLiteService: CosXmlBaseService;
let legacyService: CosXmlBaseService;

interface PendingDelete {
  service: CosXmlBaseService;
  bucket: string;
  key: string;
}

const pendingDeletes: PendingDelete[] = [];

// ================================================================
// 工具函数
// ================================================================

function newKey(operation: string, storageClass: COSStorageClass): string {
  const rand = Math.random().toString(36).substring(2, 10);
  return `harmony-sdk-storage-class/${operation}-${storageClass.toLowerCase()}-${Date.now()}-${rand}`;
}

function checkStorageClassBucket(bucket: string, storageClass: COSStorageClass): void {
  if (storageClass.startsWith('MAZ_')) {
    expect(bucket).assertEqual(TestConst.NEW_COS_BUCKET_EXPRESS_LITE);
  }
}

// ================================================================
// 基础操作封装
// ================================================================

async function putObject(service: CosXmlBaseService, bucket: string, key: string,
  storageClass: COSStorageClass): Promise<void> {
  checkStorageClassBucket(bucket, storageClass);
  const filePath = FileUtils.getFile(DATA_SIZE, `put_${Date.now()}`);
  const request = new PutObjectRequest(bucket, key, filePath);
  request.addHeader('x-cos-storage-class', storageClass);
  const result = await service.putObject(request);
  Logger.info(`putObject ${bucket}/${key} storageClass=${storageClass} httpCode=${result.httpCode}`);
  expect(result.httpCode !== undefined && result.httpCode >= 200
    && result.httpCode < 300).assertTrue();
  pendingDeletes.push({ service, bucket, key });
}

async function copyObject(service: CosXmlBaseService, region: string, bucket: string,
  sourceKey: string, targetKey: string, storageClass: COSStorageClass): Promise<void> {
  checkStorageClassBucket(bucket, storageClass);
  const request = new CopyObjectRequest(bucket, targetKey, bucket, sourceKey, region);
  request.addHeader('x-cos-storage-class', storageClass);
  request.addHeader('x-cos-metadata-directive', 'Replaced');
  const result = await service.copyObject(request);
  Logger.info(`copyObject ${bucket}/${sourceKey} -> ${targetKey} storageClass=${storageClass} httpCode=${result.httpCode}`);
  expect(result.httpCode !== undefined && result.httpCode >= 200
    && result.httpCode < 300).assertTrue();
}

// ================================================================
// 断言
// ================================================================

async function assertStorageClass(service: CosXmlBaseService, bucket: string, key: string,
  expectedStorageClass: COSStorageClass): Promise<void> {
  const headRequest = new HeadObjectRequest(bucket, key);
  const result = await service.headObject(headRequest);
  const actual = result.cosStorageClass();
  Logger.info(`headObject ${bucket}/${key} storageClass=${actual}, expected=${expectedStorageClass}`);
  // STANDARD 对象的响应可能不含 x-cos-storage-class 头
  if (expectedStorageClass === COSStorageClass.Standard && (actual === undefined || actual === '')) {
    return;
  }
  expect(actual).assertEqual(expectedStorageClass);
}

async function assertObject(service: CosXmlBaseService, bucket: string, key: string,
  expectedStorageClass: COSStorageClass): Promise<void> {
  await assertStorageClass(service, bucket, key, expectedStorageClass);
  // GetObject 校验数据完整性（上传的是 1KB 文件，读取回来大小应一致）
  const getRequest = new GetObjectArrayBufferRequest(bucket, key);
  const data = await service.getObjectToArrayBuffer(getRequest);
  expect(data !== undefined && data.byteLength === DATA_SIZE).assertTrue();
}

// ================================================================
// 公共链路：上传 → 读取 → 拷贝 → 修改存储类型 → 改回
// ================================================================

async function assertSimpleUploadReadCopyAndModify(
  service: CosXmlBaseService,
  region: string,
  bucket: string,
  storageClass: COSStorageClass,
  expectedStorageClass: COSStorageClass,
  modifiedStorageClass: COSStorageClass): Promise<void> {
  const key = newKey('simple', storageClass);

  // 1. 上传 + 校验
  await putObject(service, bucket, key, storageClass);
  await assertObject(service, bucket, key, expectedStorageClass);

  // 2. CopyObject 跨 key 拷贝 + 校验
  const copyKey = `${key}-copy`;
  await copyObject(service, region, bucket, key, copyKey, storageClass);
  pendingDeletes.push({ service, bucket, key: copyKey });
  await assertObject(service, bucket, copyKey, expectedStorageClass);

  // 3. CopyObject 自拷贝修改存储类型
  await copyObject(service, region, bucket, key, key, modifiedStorageClass);
  await assertStorageClass(service, bucket, key, modifiedStorageClass);

  // 4. CopyObject 自拷贝改回原始存储类型 + 完整校验
  await copyObject(service, region, bucket, key, key, storageClass);
  await assertObject(service, bucket, key, expectedStorageClass);
}

// ================================================================
// 测试套件
// ================================================================

export default function expressAndColdTest() {
  describe('expressAndColdTest', () => {
    beforeAll(() => {
      const context = TestUtils.getContext();
      expressService = new CosXmlBaseService(
        context,
        new CosXmlServiceConfig(TestConst.NEW_COS_BUCKET_EXPRESS_REGION),
        newCosCredential
      );
      expressLiteService = new CosXmlBaseService(
        context,
        new CosXmlServiceConfig(TestConst.NEW_COS_BUCKET_EXPRESS_LITE_REGION),
        newCosCredential
      );
      legacyService = new CosXmlBaseService(
        context,
        new CosXmlServiceConfig(TestConst.PERSIST_BUCKET_REGION),
        legacyCredential
      );
    });

    afterEach(async () => {
      const cleanupErrors: string[] = [];
      for (const pending of pendingDeletes) {
        try {
          await pending.service.deleteObject(new DeleteObjectRequest(pending.bucket, pending.key));
        } catch (e) {
          cleanupErrors.push(`${pending.bucket}/${pending.key}: ${e}`);
        }
      }
      pendingDeletes.length = 0;
      if (cleanupErrors.length > 0) {
        Logger.error(`测试对象清理失败：${cleanupErrors.join(';')}`);
        expect().assertFail();
      }
    });

    // ================================================================
    // 主用例（对齐 Android StorageClassIntegrationTest）
    // ================================================================

    it('testExpressUploadReadCopyAndModify', 0, async (done: Function) => {
      try {
        await assertSimpleUploadReadCopyAndModify(
          expressService,
          TestConst.NEW_COS_BUCKET_EXPRESS_REGION,
          TestConst.NEW_COS_BUCKET_EXPRESS,
          COSStorageClass.EXPRESS,
          COSStorageClass.EXPRESS,
          COSStorageClass.Standard);
      } catch (e) {
        TestUtils.printError(e);
        expect().assertFail();
      }
      done();
    })

    it('testExpressOnMazBucketUploadReadCopyAndModify', 0, async (done: Function) => {
      try {
        // 多 AZ 桶上传 EXPRESS，后端自动转为 MAZ_EXPRESS
        await assertSimpleUploadReadCopyAndModify(
          expressLiteService,
          TestConst.NEW_COS_BUCKET_EXPRESS_LITE_REGION,
          TestConst.NEW_COS_BUCKET_EXPRESS_LITE,
          COSStorageClass.EXPRESS,
          COSStorageClass.MAZ_EXPRESS,
          COSStorageClass.MAZ_Standard);
      } catch (e) {
        TestUtils.printError(e);
        expect().assertFail();
      }
      done();
    })

    it('testMazExpressUploadReadCopyAndModify', 0, async (done: Function) => {
      try {
        await assertSimpleUploadReadCopyAndModify(
          expressLiteService,
          TestConst.NEW_COS_BUCKET_EXPRESS_LITE_REGION,
          TestConst.NEW_COS_BUCKET_EXPRESS_LITE,
          COSStorageClass.MAZ_EXPRESS,
          COSStorageClass.MAZ_EXPRESS,
          COSStorageClass.MAZ_Standard);
      } catch (e) {
        TestUtils.printError(e);
        expect().assertFail();
      }
      done();
    })

    it('testColdUploadReadCopyAndModify', 0, async (done: Function) => {
      try {
        // 单 AZ COLD 发往 EXPRESS 桶（ap-singapore）
        await assertSimpleUploadReadCopyAndModify(
          expressService,
          TestConst.NEW_COS_BUCKET_EXPRESS_REGION,
          TestConst.NEW_COS_BUCKET_EXPRESS,
          COSStorageClass.COLD,
          COSStorageClass.COLD,
          COSStorageClass.Standard);
      } catch (e) {
        TestUtils.printError(e);
        expect().assertFail();
      }
      done();
    })

    it('testMazColdUploadReadCopyAndModify', 0, async (done: Function) => {
      try {
        await assertSimpleUploadReadCopyAndModify(
          expressLiteService,
          TestConst.NEW_COS_BUCKET_EXPRESS_LITE_REGION,
          TestConst.NEW_COS_BUCKET_EXPRESS_LITE,
          COSStorageClass.MAZ_COLD,
          COSStorageClass.MAZ_COLD,
          COSStorageClass.MAZ_Standard);
      } catch (e) {
        TestUtils.printError(e);
        expect().assertFail();
      }
      done();
    })

    it('testLegacyBucketConvertsExpressToStandard', 0, async (done: Function) => {
      // 往普通桶上传 EXPRESS，后端自动转为 STANDARD
      const key = newKey('legacy', COSStorageClass.EXPRESS);
      try {
        await putObject(legacyService, TestConst.PERSIST_BUCKET, key, COSStorageClass.EXPRESS);
        await assertObject(legacyService, TestConst.PERSIST_BUCKET, key, COSStorageClass.Standard);
      } catch (e) {
        TestUtils.printError(e);
        expect().assertFail();
      }
      done();
    })

    // ================================================================
    // 分块上传专项（需求验收：分块上传正确携带 x-cos-storage-class 头）
    // ================================================================

    it('uploadMultipartExpress', 0, async (done: Function) => {
      // UploadTask.simpleUploadLimit 默认 1MB，造 2MB 文件强制走分块上传
      const cosPath = newKey('multipart', COSStorageClass.EXPRESS);
      const filePath = FileUtils.getFile(2 * 1024 * 1024, 'expressMultipart');
      const putRequest = new PutObjectRequest(TestConst.NEW_COS_BUCKET_EXPRESS, cosPath, filePath);
      putRequest.addHeader('x-cos-storage-class', COSStorageClass.EXPRESS);
      // 分块上传成功后需要清理
      pendingDeletes.push({
        service: expressService,
        bucket: TestConst.NEW_COS_BUCKET_EXPRESS,
        key: cosPath
      });
      const task: UploadTask = expressService.upload(putRequest);
      task.onResult = {
        onSuccess: async (request, result) => {
          Logger.info('uploadMultipartExpress upload success');
          try {
            await assertStorageClass(expressService, TestConst.NEW_COS_BUCKET_EXPRESS, cosPath,
              COSStorageClass.EXPRESS);
          } catch (e) {
            TestUtils.printError(e);
            expect().assertFail();
          }
          done();
        },
        onFail: (request, error) => {
          Logger.error('uploadMultipartExpress upload fail');
          TestUtils.printError(error);
          expect().assertFail();
          done();
        }
      };
      task.start();
    })
  })
}
