const { S3Client, PutObjectCommand } = require('@aws-sdk/client-s3');
const { getSignedUrl } = require('@aws-sdk/s3-request-presigner');
const crypto = require('crypto');
const cfg=()=>({region:process.env.B2_REGION,endpoint:process.env.B2_ENDPOINT||`https://s3.${process.env.B2_REGION}.backblazeb2.com`,bucket:process.env.B2_BUCKET_NAME,keyId:process.env.B2_KEY_ID,appKey:process.env.B2_APPLICATION_KEY});
const s3=()=>{const c=cfg();return new S3Client({region:c.region,endpoint:c.endpoint,forcePathStyle:true,credentials:{accessKeyId:c.keyId,secretAccessKey:c.appKey}})};
const out=(res,status,body)=>res.status(status).json(body);
async function authUser(req){
 const token=(req.headers.authorization||'').replace(/^Bearer\s+/i,'');if(!token)return null;
 const r=await fetch(process.env.SUPABASE_URL+'/auth/v1/user',{headers:{apikey:process.env.SUPABASE_ANON_KEY,Authorization:'Bearer '+token}});
 if(!r.ok)return null;return {user:await r.json(),token};
}
async function rows(path,token){
 const r=await fetch(process.env.SUPABASE_URL+'/rest/v1/'+path,{headers:{apikey:process.env.SUPABASE_ANON_KEY,Authorization:'Bearer '+token}});
 return r.ok?r.json():null;
}
module.exports=async(req,res)=>{
 if(req.method!=='POST')return out(res,405,{error:'POST only'});
 const c=cfg();if(!c.region||!c.bucket||!c.keyId||!c.appKey||!process.env.SUPABASE_URL||!process.env.SUPABASE_ANON_KEY)return out(res,503,{error:'B2 storage is not configured on this deployment yet.'});
 try{
  const a=await authUser(req);if(!a)return out(res,401,{error:'Please sign in again.'});
  const {purpose,conversationId,contentType,size}=req.body||{};
  if(!['image/jpeg','image/png','image/webp'].includes(contentType)||!Number.isFinite(Number(size))||Number(size)<=0||Number(size)>5*1024*1024)return out(res,400,{error:'Upload must be a JPG, PNG or WebP image under 5 MB.'});
  let prefix;
  if(purpose==='product'){
   const v=await rows('vendors?user_id=eq.'+encodeURIComponent(a.user.id)+'&status=eq.approved&select=user_id&limit=1',a.token);
   if(!Array.isArray(v)||!v.length)return out(res,403,{error:'Only approved vendors can upload product images.'});
   prefix='products/'+a.user.id+'/';
  }else if(purpose==='chat'){
   if(typeof conversationId!=='string'||!conversationId||conversationId.length>100)return out(res,400,{error:'Invalid conversation.'});
   const cv=await rows('conversations?id=eq.'+encodeURIComponent(conversationId)+'&select=id&limit=1',a.token);
   if(!Array.isArray(cv)||!cv.length)return out(res,403,{error:'You do not have access to this conversation.'});
   prefix='chat-files/'+conversationId+'/';
  }else return out(res,400,{error:'Unknown upload purpose.'});
  const ext=contentType==='image/png'?'png':contentType==='image/webp'?'webp':'jpg',fileKey=prefix+crypto.randomUUID()+'.'+ext;
  const uploadUrl=await getSignedUrl(s3(),new PutObjectCommand({Bucket:c.bucket,Key:fileKey,ContentType:contentType}),{expiresIn:300});
  return out(res,200,{uploadUrl,fileKey});
 }catch(e){console.error('B2 upload error',e);return out(res,500,{error:'Could not prepare the upload. Please try again.'});}
};