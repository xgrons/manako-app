import org.objectweb.asm.ClassReader;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.Opcodes;
import org.objectweb.asm.Type;
import org.objectweb.asm.tree.ClassNode;
import org.objectweb.asm.tree.InsnList;
import org.objectweb.asm.tree.InsnNode;
import org.objectweb.asm.tree.MethodInsnNode;
import org.objectweb.asm.tree.MethodNode;
import org.objectweb.asm.tree.VarInsnNode;

import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.zip.ZipFile;

/**
 * Build-time tool (runs on the Mac, uses ASM from the Suwayomi jar). Rewrites selected
 * {@code throw new RuntimeException("Stub!")} methods of AndroidCompat's android.* classes so that
 * they delegate to {@code manako.AndroidShims}, or become plain no-op constructors. The patched
 * classes are written to the override dir, which is first on the device classpath, so the runtime
 * jar stays untouched.
 *
 * usage: java -cp <Suwayomi-Server.jar> AndroidPatcher.java <runtime.jar> <outDir>
 */
public class AndroidPatcher {
    /** Instance or static method → static AndroidShims.<Simple>_<name>(receiver?, args...). */
    record Delegate(String owner, String name, String desc) {}
    /** Constructor → call super.<init>() and return. */
    record NoopCtor(String owner, String desc) {}

    static final List<Delegate> DELEGATES = List.of(
        new Delegate("android/content/res/Resources", "getSystem", "()Landroid/content/res/Resources;"),
        new Delegate("android/content/res/Resources", "getDisplayMetrics", "()Landroid/util/DisplayMetrics;"),
        new Delegate("android/content/res/Resources", "getConfiguration", "()Landroid/content/res/Configuration;"),
        new Delegate("android/content/Context", "getSystemService", "(Ljava/lang/Class;)Ljava/lang/Object;"),
        new Delegate("android/app/ActivityManager", "getMemoryInfo", "(Landroid/app/ActivityManager$MemoryInfo;)V"),
        new Delegate("android/app/ActivityManager", "isLowRamDevice", "()Z")
    );

    static final List<NoopCtor> CTORS = List.of(
        new NoopCtor("android/util/DisplayMetrics", "()V"),
        new NoopCtor("android/content/res/Configuration", "()V"),
        new NoopCtor("android/app/ActivityManager$MemoryInfo", "()V")
    );

    public static void main(String[] args) throws Exception {
        Path out = Path.of(args[1]);
        try (ZipFile jar = new ZipFile(args[0])) {
            java.util.Set<String> owners = new java.util.TreeSet<>();
            DELEGATES.forEach(d -> owners.add(d.owner));
            CTORS.forEach(c -> owners.add(c.owner));
            for (String owner : owners) {
                ClassNode cn = new ClassNode();
                try (InputStream in = jar.getInputStream(jar.getEntry(owner + ".class"))) {
                    new ClassReader(in).accept(cn, 0);
                }
                int patched = 0;
                for (MethodNode m : cn.methods) {
                    for (Delegate d : DELEGATES) {
                        if (d.owner.equals(owner) && d.name.equals(m.name) && d.desc.equals(m.desc)) { delegate(cn, m); patched++; }
                    }
                    for (NoopCtor c : CTORS) {
                        if (c.owner.equals(owner) && m.name.equals("<init>") && c.desc.equals(m.desc)) { noopCtor(cn, m); patched++; }
                    }
                }
                ClassWriter cw = new ClassWriter(ClassWriter.COMPUTE_MAXS);
                cn.accept(cw);
                Path p = out.resolve(owner + ".class");
                Files.createDirectories(p.getParent());
                Files.write(p, cw.toByteArray());
                System.out.println("patched " + owner + " (" + patched + " methods)");
            }
        }
    }

    static void delegate(ClassNode cn, MethodNode m) {
        boolean isStatic = (m.access & Opcodes.ACC_STATIC) != 0;
        Type mt = Type.getMethodType(m.desc);
        Type[] params = mt.getArgumentTypes();
        Type[] shimParams = params;
        if (!isStatic) {
            shimParams = new Type[params.length + 1];
            shimParams[0] = Type.getObjectType(cn.name);
            System.arraycopy(params, 0, shimParams, 1, params.length);
        }
        String simple = cn.name.substring(cn.name.lastIndexOf('/') + 1).replace('$', '_');
        String shimDesc = Type.getMethodDescriptor(mt.getReturnType(), shimParams);

        InsnList il = new InsnList();
        int slot = 0;
        if (!isStatic) { il.add(new VarInsnNode(Opcodes.ALOAD, 0)); slot = 1; }
        for (Type t : params) { il.add(new VarInsnNode(t.getOpcode(Opcodes.ILOAD), slot)); slot += t.getSize(); }
        il.add(new MethodInsnNode(Opcodes.INVOKESTATIC, "manako/AndroidShims", simple + "_" + m.name, shimDesc, false));
        if (mt.getReturnType().equals(Type.getType(Object.class)) == false && mt.getReturnType().getSort() == Type.OBJECT) {
            il.add(new org.objectweb.asm.tree.TypeInsnNode(Opcodes.CHECKCAST, mt.getReturnType().getInternalName()));
        }
        il.add(new InsnNode(mt.getReturnType().getOpcode(Opcodes.IRETURN)));
        replace(m, il);
    }

    static void noopCtor(ClassNode cn, MethodNode m) {
        InsnList il = new InsnList();
        il.add(new VarInsnNode(Opcodes.ALOAD, 0));
        il.add(new MethodInsnNode(Opcodes.INVOKESPECIAL, cn.superName, "<init>", "()V", false));
        il.add(new InsnNode(Opcodes.RETURN));
        replace(m, il);
    }

    static void replace(MethodNode m, InsnList il) {
        m.instructions.clear();
        m.instructions.add(il);
        m.tryCatchBlocks.clear();
        if (m.localVariables != null) m.localVariables.clear();
        m.access &= ~(Opcodes.ACC_ABSTRACT | Opcodes.ACC_NATIVE);
    }
}
