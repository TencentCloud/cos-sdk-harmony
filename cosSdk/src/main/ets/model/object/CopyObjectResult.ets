import { CosXmlResult } from '../CosXmlResult';
import { StringUtils, XmlUtils } from '@tencentcloud/foundation';

/**
 * 拷贝对象（PUT Object Copy）响应。
 *
 * 成功时响应体为：
 * ```xml
 * <CopyObjectResult>
 *   <ETag>"..."</ETag>
 *   <LastModified>...</LastModified>
 * </CopyObjectResult>
 * ```
 */
export class CopyObjectResult extends CosXmlResult {
  /**
   * 拷贝后对象的 ETag
   */
  public eTag?: string;
  /**
   * 拷贝后对象的最后修改时间，ISO8601 字符串
   */
  public lastModified?: string;

  contentParser(arrayBuffer: ArrayBuffer) {
    super.contentParser(arrayBuffer);
    if (!arrayBuffer) {
      return;
    }
    let result = XmlUtils.xml2obj(StringUtils.arrayBuffer2String(arrayBuffer), true);
    if (result && result['copyObjectResult']) {
      this.eTag = result['copyObjectResult']['eTag'];
      this.lastModified = result['copyObjectResult']['lastModified'];
    }
  }
}
