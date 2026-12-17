// Only inspect a changed node when the page has registered observers.
// Snapshots use the bridge's stable handles, never copies of whole subtrees.
const legadoPageMutations = r'''
  const observers=new Map();
  class PageObserver {
    constructor(fn){
      if(typeof fn!=='function')throw TypeError('Callback required');
      this.fn=fn;
    }
    observe(target,opts={}){
      if(!ids.has(target))throw TypeError('Expected node');
      if(!observers.has(this)){
        if(observers.size>=32)throw Error('Too many observers');
        observers.set(this,{targets:new Map(),records:[]});
      }
      observers.get(this).targets.set(target,{
        ...opts,attributes:opts.attributes??!!(opts.attributeFilter||opts.attributeOldValue),
        characterData:opts.characterData??!!opts.characterDataOldValue
      });
    }
    disconnect(){this.takeRecords();observers.delete(this);}
    takeRecords(){return observers.get(this)?.records.splice(0)??[];}
  }
  const watch=(target,type='childList',name=null)=>{
    if(!target)return noop;
    const notify=new Map();
    for(const [observer,state] of observers){
      for(const [root,opts] of state.targets){
        if(!opts[type]||(root!==target&&!(opts.subtree&&root.contains(target))))continue;
        if(name&&opts.attributeFilter&&!opts.attributeFilter.includes(name))continue;
        const old=type==='attributes'?opts.attributeOldValue:opts.characterDataOldValue;
        notify.set(observer,!!(old||notify.get(observer)));
      }
    }
    if(!notify.size)return noop;
    const before=type==='childList'?target.childNodes:[];
    const old=type==='attributes'?target.getAttribute(name):
      type==='characterData'?target.textContent:null;
    return ()=>{
      const after=type==='childList'?target.childNodes:[];
      const prior=new Set(before),next=new Set(after);
      const added=after.filter(x=>!prior.has(x)),removed=before.filter(x=>!next.has(x));
      if(type==='childList'&&!added.length&&!removed.length)return;
      for(const [observer,saveOld] of notify){
        const state=observers.get(observer);
        if(!state||state.records.length>=128)continue;
        if(!state.queued){
          state.queued=true;
          microtask(()=>{
            state.queued=false;
            if(state.records.length)observer.fn.call(observer,state.records.splice(0),observer);
          });
        }
        state.records.push({type,target,attributeName:name,attributeNamespace:null,
          oldValue:saveOld?old:null,addedNodes:asList(added),removedNodes:asList(removed)});
      }
    };
  };
  const change=(el,action,a,b)=>{
    let done,detached;
    if(observers.size){
      switch(action){
        case 'set':done=watch(el,'attributes',a);break;
        case 'remove':done=watch(el.parentNode);break;
        case 'insert':
          detached=watch(wrap(a)?.parentNode);
          done=watch(el);break;
        case 'putText':done=watch(el,el.nodeType===3?'characterData':'childList');break;
        case 'putHtml':done=watch(el);break;
        case 'adjacent':done=watch(a==='beforebegin'||a==='afterend'?el.parentNode:el);break;
        case 'write':{
          const parent=el.parentElement;
          done=watch(!parent||parent.tagName==='HEAD'?doc.body:parent);break;
        }
      }
    }
    const result=call(action,ids.get(el),a,b);
    detached?.();done?.();
    return result;
  };
''';
