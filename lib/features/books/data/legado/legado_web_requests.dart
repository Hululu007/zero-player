// Request and Response provide URL, signal and body semantics only. Never
// install a native fetch handler or forward page headers, methods or bodies.
const legadoPageRequests = r'''
  const response=url=>{
    const body=call('load',0,String(url));
    if(!body)throw TypeError('Resource unavailable');
    return body;
  };
  const NativeRequest=globalThis.Request;
  class PageRequest extends NativeRequest {
    constructor(input,options){
      super(input instanceof NativeRequest?input:new URL(String(input),loc.href).href,options);
    }
  }
  const withUrl=(res,url)=>{
    const clone=res.clone.bind(res);
    Object.defineProperties(res,{
      url:{value:url},clone:{value:()=>withUrl(clone(),url)}
    });
    return res;
  };
  const pageFetch=async(input,opts)=>{
    const request=new PageRequest(input,opts);
    if(request.method!=='GET'||request.body!=null)throw TypeError('GET only');
    await Promise.resolve();
    if(request.signal.aborted)throw request.signal.reason;
    const url=request.url.split('#')[0];
    return withUrl(new Response(response(url),{status:200,statusText:'OK'}),url);
  };

  class XHR {
    readyState=0;status=0;statusText='';responseText='';responseType='';
    response=null;responseURL='';
    #url;#async;#pending=false;#timer=0;#version=0;
    addEventListener=listen;removeEventListener=off;dispatchEvent=dispatch;
    #reset(){
      clear(this.#timer);
      this.#pending=false;this.#version++;
      this.status=0;this.statusText='';this.responseText='';
      this.response=null;this.responseURL='';
    }
    #state(next){this.readyState=next;emit(this,'readystatechange');}
    open(method,url,async=true){
      if(String(method).toUpperCase()!=='GET')throw TypeError('GET only');
      this.#reset();
      this.#url=new URL(String(url),loc.href).href.split('#')[0];
      this.#async=!!async;
      this.#state(1);
    }
    abort(){
      const pending=this.#pending;
      this.#reset();
      const version=this.#version;
      if(pending){
        this.#state(4);
        emit(this,'abort');emit(this,'loadend');
      }
      if(version===this.#version)this.readyState=0;
    }
    send(body){
      if(this.readyState!==1||this.#pending||body!=null)throw Error('Invalid request');
      const version=this.#version;
      this.#pending=true;
      const run=()=>{
        if(version!==this.#version)return;
        let data;
        try{data=response(this.#url);}catch(_){}
        if(data!=null){
          this.status=200;this.statusText='OK';this.responseURL=this.#url;
          this.#state(2);
          if(version!==this.#version)return;
          this.responseText=data;
          if(this.#async){
            this.#state(3);
            if(version!==this.#version)return;
          }
          if(this.responseType==='json'){
            try{this.response=parse(data);}catch(_){this.response=null;}
          }else if(this.responseType==='arraybuffer'){
            this.response=new TextEncoder().encode(data).buffer;
          }else this.response=data;
          emit(this,'progress');
          if(version!==this.#version)return;
        }
        this.#pending=false;
        this.#state(4);
        if(version!==this.#version)return;
        emit(this,data!=null?'load':'error');emit(this,'loadend');
      };
      if(!this.#async)return run();
      emit(this,'loadstart');
      if(version===this.#version)this.#timer=later(run,0);
    }
    setRequestHeader(){}
    overrideMimeType(){}
    getAllResponseHeaders(){return '';}
    getResponseHeader(){return null;}
  }
  ['UNSENT','OPENED','HEADERS_RECEIVED','LOADING','DONE'].forEach((name,value)=>{
    Object.defineProperty(XHR,name,{value});
    Object.defineProperty(XHR.prototype,name,{value});
  });
''';
