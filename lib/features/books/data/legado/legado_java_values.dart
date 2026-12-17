/// A closed set of value operations for older Rhino rules. There is no JVM,
/// class loader, reflection, filesystem, HTTP client or general host bridge.
const legadoJavaValues = r'''
const [JavaImporter,Packages] = (() => {
  const freeze = Object.freeze;
  const namespace = entries => freeze(Object.assign(Object.create(null),entries));
  const bytes = value => Array.isArray(value) || ArrayBuffer.isView(value);
  function JavaString(value,...options) {
    let text;
    if (bytes(value)) {
      let data = Array.from(value);
      if (options.length >= 2) {
        const [start,length] = options.splice(0,2);
        data = data.slice(start,start+length);
      }
      text = java.bytesToStr(data,options[0] ?? 'utf-8');
    } else {
      text = value === undefined ? '' : String(value);
    }
    return new.target ? new String(text) : text;
  }
  JavaString.prototype = String.prototype;
  Object.defineProperty(String.prototype,'getBytes',{
    value:function(charset='utf-8'){return java.strToBytes(String(this),charset);}
  });
  const from64 = input => java.base64DecodeToByteArray(
    bytes(input) ? java.bytesToStr(input,'ascii') : String(input)) ?? [];
  const encoder = flags => namespace({
    encodeToString: data => java.base64EncodeBytes(data,flags),
    encode: data => java.strToBytes(java.base64EncodeBytes(data,flags)),
    withoutPadding: () => encoder(flags|1)
  });
  const decoder = namespace({decode:from64});
  const Base64 = namespace({
    DEFAULT:0, NO_PADDING:1, NO_WRAP:2, CRLF:4, URL_SAFE:8,
    decode:from64,
    encodeToString:(input,flags=0)=>java.base64EncodeBytes(input,flags),
    encode:(input,flags=0)=>encoder(flags).encode(input),
    getDecoder:()=>decoder, getUrlDecoder:()=>decoder,
    getEncoder:()=>encoder(2), getUrlEncoder:()=>encoder(10)
  });
  const copy = (input,start,end) => {
    if (!bytes(input) || !Number.isInteger(start) || !Number.isInteger(end) ||
        start < 0 || start > input.length || end < start || end-start > 65535)
      throw new RangeError('Invalid byte slice');
    const data=Array.from(input.slice(start,end));
    while(data.length<end-start) data.push(0);
    return data;
  };
  function SecretKeySpec(data, ...args) {
    const key = args.length===3 ? copy(data,args[0],args[0]+args[1]) : Array.from(data);
    return namespace({getEncoded:()=>key.slice()});
  }
  function IvParameterSpec(data,offset=0,length=data.length) {
    const iv=copy(data,offset,offset+length);
    return namespace({getIV:()=>iv.slice()});
  }
  function DESKeySpec(data,offset=0) {
    return SecretKeySpec(copy(data,offset,offset+8),'DES');
  }
  const Cipher = namespace({
    ENCRYPT_MODE:1, DECRYPT_MODE:2,
    getInstance:algorithm => {
      let run;
      return namespace({
        init:(mode,key,iv)=>{
          if (mode!==1 && mode!==2) throw new Error('Invalid operation');
          const transform=java.createSymmetricCrypto(algorithm,key.getEncoded(),iv?.getIV() ?? []);
          run = mode===1 ? transform.encrypt : transform.decrypt;
        },
        doFinal:(data,offset=0,length=data.length)=>run(copy(data,offset,offset+length))
      });
    }
  });
  const Mac = namespace({getInstance:algorithm=>{
    let key;
    return namespace({
      init:spec=>{ key=spec.getEncoded(); },
      doFinal:data=>java.HMacBytes(data,algorithm,key)
    });
  }});
  const spec=namespace({SecretKeySpec,IvParameterSpec,DESKeySpec});
  const crypto=namespace({spec,Cipher,Mac,SecretKeyFactory:namespace({
    getInstance:()=>namespace({generateSecret:spec=>spec})
  })});
  const lang=namespace({String:JavaString});
  const util=namespace({Base64,Arrays:namespace({copyOfRange:copy}),
    UUID:namespace({randomUUID:java.randomUUID})});
  const androidUtil=namespace({Base64});
  const empty=namespace({});
  const security=namespace({spec:empty,interfaces:empty});
  const ZipUtil=namespace({unGzip:java.unGzipBytes});
  const packages=namespace({
    java:namespace({lang,util,io:empty,security}),
    javax:namespace({crypto}),
    android:namespace({util:androidUtil}),
    cn:namespace({hutool:namespace({core:namespace({util:namespace({ZipUtil})})})})
  });
  const allowed=new Set([spec,crypto,lang,util,androidUtil,security,empty]);
  function Importer(...initial) {
    const scope=Object.create(null);
    const load = (...values)=>{
      for(const pkg of values){
        if (!allowed.has(pkg)) throw new Error('Unsupported package');
        Object.assign(scope,pkg);
      }
    };
    Object.defineProperty(scope,'importPackage',{value:load});
    load(...initial);
    return scope;
  }
  return [Importer,packages];
})();
''';
