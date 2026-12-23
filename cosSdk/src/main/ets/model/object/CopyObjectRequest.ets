import { ObjectRequest } from './ObjectRequest';
import http from '@ohos.net.http';
import { ContentType, HttpHeader, RequestBodySerializer } from '@tencentcloud/foundation';
import { getCotnentType } from '../../common/Constants';
import { CosInvalidArgumentError } from '../../error/CosInvalidArgumentError';

/**
 * 拷贝对象（PUT Object Copy）请求。
 *
 * 支持两种典型用法：
 *  1. 跨路径/跨桶拷贝：源与目标 bucket/cosPath 不同；
 *  2. 自拷贝修改对象元数据或存储类型：源与目标 bucket/cosPath 相同，
 *     搭配 `x-cos-metadata-directive: Replaced` 与 `x-cos-storage-class: <目标存储类型>`，
 *     可实现 EXPRESS / EXPRESS_LITE / MAZ_EXPRESS / MAZ_EXPRESS_LITE / COLD / MAZ_COLD
 *     等存储类型之间的转换。
 *
 * API 文档：https://cloud.tencent.com/document/product/436/10881
 */
export class CopyObjectRequest extends ObjectRequest {
  /**
   * 源存储桶，格式 BucketName-APPID
   */
  public sourceBucket: string;
  /**
   * 源对象 cosPath（不要以 / 开头）
   */
  public sourceCosPath: string;
  /**
   * 源存储桶所在地域，例如 ap-guangzhou
   */
  public sourceRegion: string;

  constructor(bucket: string, cosPath: string, sourceBucket: string, sourceCosPath: string, sourceRegion: string) {
    super(bucket, cosPath);
    this.sourceBucket = sourceBucket;
    this.sourceCosPath = sourceCosPath;
    this.sourceRegion = sourceRegion;
  }

  public getMethod(): http.RequestMethod {
    return http.RequestMethod.PUT;
  }

  public getBodySerializer(): RequestBodySerializer | undefined {
    // CopyObject 请求体必须为空，但 content-length 不能缺省
    return RequestBodySerializer.wrap(ContentType.OCTET_STREAM, undefined);
  }

  public getHeaders(): Map<string, string> {
    if (!super.getHeaders().get(HttpHeader.CONTENT_TYPE)) {
      this.addHeader(HttpHeader.CONTENT_TYPE, getCotnentType(this.cosPath));
    }
    if (!this.headers.get('x-cos-copy-source')) {
      this.addHeader('x-cos-copy-source', CopyObjectRequest.buildCopySource(
        this.sourceBucket, this.sourceRegion, this.sourceCosPath));
    }
    return this.headers;
  }

  public checkParameters() {
    super.checkParameters();
    if (!this.sourceBucket) {
      throw new CosInvalidArgumentError('sourceBucket must not be null');
    }
    if (!this.sourceCosPath) {
      throw new CosInvalidArgumentError('sourceCosPath must not be null');
    }
    if (!this.sourceRegion) {
      throw new CosInvalidArgumentError('sourceRegion must not be null');
    }
  }

  /**
   * 构造 x-cos-copy-source 头。
   * 格式：<sourceBucket>.cos.<sourceRegion>.myqcloud.com/<urlEncodedSourceCosPath>
   * 路径中的每一段的保留字符按 RFC3986 编码；段间分隔符 / 保留。
   */
  private static buildCopySource(sourceBucket: string, sourceRegion: string, sourceCosPath: string): string {
    const encodedPath = sourceCosPath.split('/').map((seg) => encodeURIComponent(seg)).join('/');
    return `${sourceBucket}.cos.${sourceRegion}.myqcloud.com/${encodedPath}`;
  }
}
