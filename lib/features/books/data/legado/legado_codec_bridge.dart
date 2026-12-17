// Both the legacy static calls and the object API pass the same narrow
// arguments to the codec. A byte[] must not be stringified as "1,-2,3".
const legadoCodecBridge = r'''
((request) => {
  const value = v => Array.isArray(v) || ArrayBuffer.isView(v) ? Array.from(v) : String(v);
  const convert = (name,args) => {
    const result = request('codec',name,args);
    if (result === null) throw new Error('Invalid rule data or transformation');
    return result;
  };
  const digest = (name,data,algorithm,key,format) =>
    convert(name,[String(algorithm),String(data),String(key),format]);
  const create = (transformation,key,iv) => {
    const config = [String(transformation),value(key),value(iv ?? '')];
    const apply = (op,data,charset = 'utf-8') =>
      convert('cipher',[...config,op,value(data),String(charset)]);
    return Object.freeze({
      encrypt: data => apply('encrypt',data),
      encryptHex: data => apply('encryptHex',data),
      encryptBase64: data => apply('encryptBase64',data),
      decrypt: data => apply('decrypt',data),
      decryptStr: (data,charset) => apply('decryptStr',data,charset),
    });
  };
  const legacy = op => (data,key,transformation,iv) =>
    create(transformation,key,iv)[op](data);
  const from64 = str => request('base64Bytes',String(str));
  const triple = (op,decodeKey) => (data,key,mode,padding,iv) =>
    create('DESede/'+mode+'/'+padding,decodeKey ? from64(key) : key,iv)[op](data);
  return Object.freeze({
    randomUUID: () => convert('uuid',[]),
    digestHex: (data,alg) => digest('digest',data,alg,'','hex'),
    digestBase64Str: (data,alg) => digest('digest',data,alg,'','base64'),
    HMacHex: (data,alg,key) => digest('hmac',data,alg,key,'hex'),
    HMacBase64: (data,alg,key) => digest('hmac',data,alg,key,'base64'),
    HMacBytes: (data,alg,key) => convert('hmac',[String(alg),value(data),value(key),'bytes']),
    base64EncodeBytes: (bytes,flags) => convert('binary64',[Array.from(bytes),flags]),
    unGzipBytes: bytes => convert('gunzip',[Array.from(bytes)]),
    createSymmetricCrypto: create,
    aesDecodeToByteArray: legacy('decrypt'),
    aesBase64DecodeToByteArray: legacy('decrypt'),
    aesDecodeToString: legacy('decryptStr'),
    aesBase64DecodeToString: legacy('decryptStr'),
    aesEncodeToByteArray: legacy('encrypt'),
    // This deprecated alias calls decryptStr in Legado's JsEncodeUtils.
    aesEncodeToString: legacy('decryptStr'),
    aesEncodeToBase64ByteArray: (...args) =>
      request('strToBytes',legacy('encryptBase64')(...args),'utf-8'),
    aesEncodeToBase64String: legacy('encryptBase64'),
    aesDecodeArgsBase64Str: (data,key,mode,padding,iv) =>
      create('AES/'+mode+'/'+padding,from64(key),from64(iv)).decryptStr(data),
    aesEncodeArgsBase64Str: (data,key,mode,padding,iv) =>
      create('AES/'+mode+'/'+padding,key,iv).encryptBase64(data),
    desDecodeToString: legacy('decryptStr'),
    desBase64DecodeToString: legacy('decryptStr'),
    desEncodeToString: (data,key,transformation,iv) =>
      convert('cipher',[String(transformation),value(key),value(iv ?? ''),'encryptText',value(data),'utf-8']),
    desEncodeToBase64String: legacy('encryptBase64'),
    tripleDESDecodeStr: triple('decryptStr',false),
    tripleDESDecodeArgsBase64Str: triple('decryptStr',true),
    tripleDESEncodeBase64Str: triple('encryptBase64',false),
    tripleDESEncodeArgsBase64Str: triple('encryptBase64',true),
  });
})(request)
''';
